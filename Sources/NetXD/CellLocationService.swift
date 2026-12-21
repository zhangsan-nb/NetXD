import CoreLocation
import Foundation

struct ServingCellInfo: Equatable, Hashable {
    let radioType: String // "lte", "wcdma", "gsm"
    let mcc: Int
    let mnc: Int
    let tac: Int
    let cellID: Int
}

enum CellLocationSource: String, Equatable {
    case cellocation
    case beaconDB

    var badgeText: String {
        switch self {
        case .cellocation: return "cellocation"
        case .beaconDB: return "BeaconDB 兜底"
        }
    }

    var isFallback: Bool {
        self == .beaconDB
    }
}

struct CellLocationResult: Equatable {
    let cell: ServingCellInfo
    let latitude: Double
    let longitude: Double
    let radiusMeters: Int?
    let address: String
    let shortArea: String?
    let source: CellLocationSource

    var coordinateText: String {
        String(format: "%.4f, %.4f", latitude, longitude)
    }

    var metaText: String {
        if let radiusMeters, radiusMeters > 0 {
            return "\(coordinateText) · 半径约 \(radiusMeters)m"
        }
        return coordinateText
    }
}

enum CellLocationLookupOutcome: Equatable {
    case found(CellLocationResult)
    case notFound
    case failed(String)
}

final class CellLocationService {
    private let session: URLSession
    private let geocoder = CLGeocoder()
    private var cache: [ServingCellInfo: CellLocationResult] = [:]
    private let cacheLock = NSLock()

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 10
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    func lookup(
        cell: ServingCellInfo,
        forceRefresh: Bool = false,
        completion: @escaping (CellLocationLookupOutcome) -> Void
    ) {
        if !forceRefresh, let cached = cachedResult(for: cell) {
            DispatchQueue.main.async {
                completion(.found(cached))
            }
            return
        }

        queryCellocation(cell: cell) { [weak self] primary in
            guard let self else { return }
            switch primary {
            case .hit(let lat, let lon, let radius, let rawAddress):
                self.finishWithCoordinates(
                    cell: cell,
                    latitude: lat,
                    longitude: lon,
                    radiusMeters: radius,
                    fallbackAddress: rawAddress,
                    source: .cellocation,
                    completion: completion
                )
            case .miss(let primaryError):
                self.queryBeaconDB(cell: cell) { [weak self] secondary in
                    guard let self else { return }
                    switch secondary {
                    case .hit(let lat, let lon, let radius, _):
                        self.finishWithCoordinates(
                            cell: cell,
                            latitude: lat,
                            longitude: lon,
                            radiusMeters: radius,
                            fallbackAddress: nil,
                            source: .beaconDB,
                            completion: completion
                        )
                    case .miss(let secondaryError):
                        let outcome: CellLocationLookupOutcome
                        if primaryError != nil && secondaryError != nil {
                            outcome = .failed(primaryError ?? secondaryError ?? "网络请求失败")
                        } else {
                            outcome = .notFound
                        }
                        DispatchQueue.main.async {
                            completion(outcome)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Cache

    private func cachedResult(for cell: ServingCellInfo) -> CellLocationResult? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cache[cell]
    }

    private func storeCachedResult(_ result: CellLocationResult) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        cache[result.cell] = result
    }

    // MARK: - Provider 1: api.cellocation.com (HTTP :81)

    private enum RawQueryResult {
        case hit(lat: Double, lon: Double, radius: Int?, rawAddress: String?)
        case miss(networkError: String?)
    }

    private func queryCellocation(cell: ServingCellInfo, completion: @escaping (RawQueryResult) -> Void) {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "api.cellocation.com"
        components.port = 81
        components.path = "/cell/"
        components.queryItems = [
            URLQueryItem(name: "mcc", value: String(cell.mcc)),
            URLQueryItem(name: "mnc", value: String(cell.mnc)),
            URLQueryItem(name: "lac", value: String(cell.tac)),
            URLQueryItem(name: "ci", value: String(cell.cellID)),
            URLQueryItem(name: "output", value: "json"),
            URLQueryItem(name: "coord", value: "wgs84")
        ]

        guard let url = components.url else {
            completion(.miss(networkError: nil))
            return
        }

        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue("NetXD/1.1", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.miss(networkError: error.localizedDescription))
                return
            }
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(.miss(networkError: nil))
                return
            }

            if let ok = json["ok"] as? Bool, !ok {
                completion(.miss(networkError: nil))
                return
            }
            if let errcode = Self.parseInt(json["errcode"]), errcode != 0 {
                completion(.miss(networkError: nil))
                return
            }

            guard let lat = Self.parseDouble(json["lat"]),
                  let lon = Self.parseDouble(json["lon"] ?? json["lng"]),
                  Self.isValidCoordinate(lat: lat, lon: lon) else {
                completion(.miss(networkError: nil))
                return
            }

            let radius = Self.parseInt(json["radius"] ?? json["accuracy"])
            let rawAddress = (json["address"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            completion(.hit(lat: lat, lon: lon, radius: radius, rawAddress: rawAddress))
        }.resume()
    }

    // MARK: - Provider 2: BeaconDB (HTTPS fallback, IP fallback disabled)

    private func queryBeaconDB(cell: ServingCellInfo, completion: @escaping (RawQueryResult) -> Void) {
        guard let url = URL(string: "https://api.beacondb.net/v1/geolocate") else {
            completion(.miss(networkError: nil))
            return
        }

        let payload: [String: Any] = [
            "cellTowers": [
                [
                    "radioType": cell.radioType,
                    "mobileCountryCode": cell.mcc,
                    "mobileNetworkCode": cell.mnc,
                    "locationAreaCode": cell.tac,
                    "cellId": cell.cellID
                ]
            ],
            "fallbacks": [
                "ipf": false
            ]
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
            completion(.miss(networkError: nil))
            return
        }

        var request = URLRequest(url: url, timeoutInterval: 6)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("NetXD/1.1", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.miss(networkError: error.localizedDescription))
                return
            }
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                completion(.miss(networkError: nil))
                return
            }

            // Never accept IP-based fallback as a cell tower location
            if json["fallback"] != nil {
                completion(.miss(networkError: nil))
                return
            }

            guard let location = json["location"] as? [String: Any],
                  let lat = Self.parseDouble(location["lat"]),
                  let lon = Self.parseDouble(location["lng"] ?? location["lon"]),
                  Self.isValidCoordinate(lat: lat, lon: lon) else {
                completion(.miss(networkError: nil))
                return
            }

            let accuracy = Self.parseInt(json["accuracy"])
            completion(.hit(lat: lat, lon: lon, radius: accuracy, rawAddress: nil))
        }.resume()
    }

    // MARK: - Reverse Geocoding (Native CLGeocoder)

    private func finishWithCoordinates(
        cell: ServingCellInfo,
        latitude: Double,
        longitude: Double,
        radiusMeters: Int?,
        fallbackAddress: String?,
        source: CellLocationSource,
        completion: @escaping (CellLocationLookupOutcome) -> Void
    ) {
        let location = CLLocation(latitude: latitude, longitude: longitude)
        let locale = Locale(identifier: "zh_CN")

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.geocoder.cancelGeocode()
            self.geocoder.reverseGeocodeLocation(location, preferredLocale: locale) { [weak self] placemarks, _ in
                guard let self else { return }
                let formatted = Self.formatPlacemark(
                    placemarks?.first,
                    fallbackAddress: fallbackAddress,
                    latitude: latitude,
                    longitude: longitude
                )
                let result = CellLocationResult(
                    cell: cell,
                    latitude: latitude,
                    longitude: longitude,
                    radiusMeters: radiusMeters,
                    address: formatted.fullAddress,
                    shortArea: formatted.shortArea,
                    source: source
                )
                self.storeCachedResult(result)
                DispatchQueue.main.async {
                    completion(.found(result))
                }
            }
        }
    }

    private static func formatPlacemark(
        _ placemark: CLPlacemark?,
        fallbackAddress: String?,
        latitude: Double,
        longitude: Double
    ) -> (fullAddress: String, shortArea: String?) {
        if let p = placemark {
            var parts: [String] = []
            for item in [p.administrativeArea, p.locality, p.subLocality, p.thoroughfare] {
                guard let text = item?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty else { continue }
                if !parts.contains(text) {
                    parts.append(text)
                }
            }
            if !parts.isEmpty {
                let short = p.subLocality ?? p.locality ?? p.administrativeArea
                return (parts.prefix(3).joined(separator: " · "), short)
            }
        }

        if let fallbackAddress, !fallbackAddress.isEmpty {
            return (fallbackAddress, nil)
        }

        return (String(format: "%.4f, %.4f", latitude, longitude), nil)
    }

    // MARK: - Helpers

    private static func parseDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func parseInt(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d.rounded()) }
        if let n = value as? NSNumber { return Int(n.doubleValue.rounded()) }
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let i = Int(trimmed) { return i }
            if let d = Double(trimmed) { return Int(d.rounded()) }
        }
        return nil
    }

    private static func isValidCoordinate(lat: Double, lon: Double) -> Bool {
        guard lat.isFinite && lon.isFinite else { return false }
        guard (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon) else { return false }
        return !(abs(lat) < 0.0001 && abs(lon) < 0.0001)
    }
}
