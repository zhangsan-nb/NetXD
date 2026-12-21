import Foundation

enum UpdateCheckState: Equatable {
    case idle
    case checking
    case upToDate(String)
    case updateAvailable(version: String, url: URL, notes: String)
    case failed(String)
}

final class UpdateCheckService {
    private static let latestReleaseURL = URL(
        string: "https://api.github.com/repos/Trouwlikesnow/NetXD/releases/latest"
    )!
    private static let lastSilentCheckKey = "lastSilentUpdateCheckTimestamp"

    private let session: URLSession

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.1.1"
    }

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        self.session = URLSession(configuration: config)
    }

    func checkSilentlyIfDue(completion: @escaping (UpdateCheckState) -> Void) {
        let last = UserDefaults.standard.double(forKey: Self.lastSilentCheckKey)
        let now = Date().timeIntervalSince1970
        guard now - last >= 24 * 3600 else { return }
        UserDefaults.standard.set(now, forKey: Self.lastSilentCheckKey)
        checkForUpdates(completion: completion)
    }

    func checkForUpdates(completion: @escaping (UpdateCheckState) -> Void) {
        let localVersion = currentVersion
        var request = URLRequest(url: Self.latestReleaseURL, timeoutInterval: 8)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NetXD/\(localVersion)", forHTTPHeaderField: "User-Agent")

        session.dataTask(with: request) { data, response, error in
            if let error {
                DispatchQueue.main.async {
                    completion(.failed(error.localizedDescription))
                }
                return
            }
            guard let http = response as? HTTPURLResponse else {
                DispatchQueue.main.async {
                    completion(.failed("无法解析服务器响应"))
                }
                return
            }
            if http.statusCode == 404 {
                DispatchQueue.main.async {
                    completion(.upToDate(localVersion))
                }
                return
            }
            guard (200..<300).contains(http.statusCode),
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tagName = json["tag_name"] as? String else {
                DispatchQueue.main.async {
                    completion(.failed("检查更新失败 (HTTP \(http.statusCode))"))
                }
                return
            }

            let remoteVersion = Self.normalizeVersion(tagName)
            let htmlURLString = (json["html_url"] as? String) ?? "https://github.com/Trouwlikesnow/NetXD/releases"
            let releaseURL = URL(string: htmlURLString) ?? URL(string: "https://github.com/Trouwlikesnow/NetXD/releases")!
            let rawNotes = (json["body"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = rawNotes.split(separator: "\n").prefix(2).joined(separator: " ")

            let outcome: UpdateCheckState
            if Self.isNewer(remote: remoteVersion, than: localVersion) {
                outcome = .updateAvailable(version: remoteVersion, url: releaseURL, notes: summary)
            } else {
                outcome = .upToDate(localVersion)
            }
            DispatchQueue.main.async {
                completion(outcome)
            }
        }.resume()
    }

    private static func normalizeVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            return String(trimmed.dropFirst())
        }
        return trimmed
    }

    private static func isNewer(remote: String, than local: String) -> Bool {
        let rParts = remote.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        let lParts = local.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
        let count = max(rParts.count, lParts.count)
        for i in 0 ..< count {
            let rv = i < rParts.count ? rParts[i] : 0
            let lv = i < lParts.count ? lParts[i] : 0
            if rv != lv { return rv > lv }
        }
        return false
    }
}
