import Foundation

struct DJOneHubSnapshot {
    let moduleDetected: Bool
    let operatorName: String
    let networkMode: String
    let signalDBM: Int?
    let registration: String
    let simInserted: Bool
    let usbMode: Int?
    let receivedBytes: Int64?
    let transmittedBytes: Int64?
}

struct SMSMessage: Decodable, Identifiable, Equatable {
    let id: String
    let sender: String
    let content: String
    let timestamp: String
    let code: String?
    let parsedDate: Date?

    private enum CodingKeys: String, CodingKey {
        case id
        case sender
        case content
        case timestamp
        case code
    }

    init(id: String, sender: String, content: String, timestamp: String, code: String?) {
        self.id = id
        self.sender = sender
        self.content = content
        self.timestamp = timestamp
        self.code = code
        self.parsedDate = Self.parseDate(timestamp)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawSender = (try? container.decodeIfPresent(String.self, forKey: .sender))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let sender = (rawSender?.isEmpty == false) ? rawSender! : "未知号码"
        let content = (try? container.decodeIfPresent(String.self, forKey: .content)) ?? ""
        let timestamp = (try? container.decodeIfPresent(String.self, forKey: .timestamp)) ?? ""
        let rawCode = (try? container.decodeIfPresent(String.self, forKey: .code))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = (rawCode?.isEmpty == false) ? rawCode : nil

        let decodedID: String
        if let stringID = try? container.decodeIfPresent(String.self, forKey: .id), !stringID.isEmpty {
            decodedID = stringID
        } else if let intID = try? container.decodeIfPresent(Int64.self, forKey: .id) {
            decodedID = String(intID)
        } else {
            decodedID = "\(timestamp)|\(sender)|\(content)"
        }

        self.id = decodedID
        self.sender = sender
        self.content = content
        self.timestamp = timestamp
        self.code = code
        self.parsedDate = Self.parseDate(timestamp)
    }

    var formattedTime: String {
        guard let date = parsedDate else {
            return timestamp.isEmpty ? "--" : timestamp
        }
        let now = Date()
        let delta = now.timeIntervalSince(date)
        if delta >= -5 && delta < 60 {
            return "刚刚"
        }
        if delta >= 60 && delta < 3600 {
            return "\(Int(delta / 60)) 分钟前"
        }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return "今天 \(Self.clockFormatter.string(from: date))"
        }
        if calendar.isDateInYesterday(date) {
            return "昨天 \(Self.clockFormatter.string(from: date))"
        }
        return Self.dateTimeFormatter.string(from: date)
    }

    private static let isoWithFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private static func parseDate(_ value: String) -> Date? {
        guard !value.isEmpty else { return nil }
        if let d = isoWithFraction.date(from: value) { return d }
        if let d = isoBasic.date(from: value) { return d }
        return nil
    }
}

struct SMSStatus: Decodable, Equatable {
    let count: Int
    let polling: Bool
    let pollIntervalSeconds: Int
    let autoCleanupME: Bool
    let lastPoll: String?
    let lastPollError: String?

    private enum CodingKeys: String, CodingKey {
        case count
        case polling
        case pollIntervalSeconds = "poll_interval_s"
        case autoCleanupME = "auto_cleanup_me"
        case lastPoll = "last_poll"
        case lastPollError = "last_poll_error"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.count = (try? container.decodeIfPresent(Int.self, forKey: .count)) ?? 0
        self.polling = (try? container.decodeIfPresent(Bool.self, forKey: .polling)) ?? false
        self.pollIntervalSeconds = (try? container.decodeIfPresent(Int.self, forKey: .pollIntervalSeconds)) ?? 8
        self.autoCleanupME = (try? container.decodeIfPresent(Bool.self, forKey: .autoCleanupME)) ?? false
        self.lastPoll = try? container.decodeIfPresent(String.self, forKey: .lastPoll)
        let err = try? container.decodeIfPresent(String.self, forKey: .lastPollError)
        self.lastPollError = (err?.isEmpty == false) ? err : nil
    }
}

struct SMSSnapshot: Equatable {
    let messages: [SMSMessage]
    let status: SMSStatus?
}

final class DJOneHubClient {
    private struct Status: Decodable {
        let operatorName: String?
        let simInserted: Bool?
        let signalDBM: Int?
        let registration: String?
        let networkMode: String?
        let usbMode: Int?
        let firmware: String?

        enum CodingKeys: String, CodingKey {
            case operatorName = "operator"
            case simInserted = "sim_inserted"
            case signalDBM = "signal_dbm"
            case registration = "reg_status_text"
            case networkMode = "network_mode"
            case usbMode = "usbnet_mode"
            case firmware
        }
    }

    private struct Traffic: Decodable {
        let receivedBytes: Int64?
        let transmittedBytes: Int64?

        enum CodingKeys: String, CodingKey {
            case receivedBytes = "session_rx_bytes"
            case transmittedBytes = "session_tx_bytes"
        }
    }

    private let baseURL = URL(string: "http://127.0.0.1:7575")!
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        session = URLSession(configuration: configuration)
    }

    func fetchSnapshot(completion: @escaping (Result<DJOneHubSnapshot, Error>) -> Void) {
        fetch(path: "/api/status", type: Status.self) { [weak self] statusResult in
            guard let self else { return }
            switch statusResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let status):
                self.fetch(path: "/api/network/traffic", type: Traffic.self) { trafficResult in
                    let traffic = try? trafficResult.get()
                    completion(.success(DJOneHubSnapshot(
                        moduleDetected: !(status.firmware ?? "").isEmpty ||
                            (status.signalDBM ?? 0) < 0,
                        operatorName: status.operatorName ?? "--",
                        networkMode: status.networkMode ?? "--",
                        signalDBM: status.signalDBM,
                        registration: status.registration ?? "--",
                        simInserted: status.simInserted ?? false,
                        usbMode: status.usbMode,
                        receivedBytes: traffic?.receivedBytes,
                        transmittedBytes: traffic?.transmittedBytes
                    )))
                }
            }
        }
    }

    func fetchCellularSignal(completion: @escaping (Int?) -> Void) {
        fetch(path: "/api/status", type: Status.self) { result in
            completion((try? result.get())?.signalDBM)
        }
    }

    func fetchSMS(completion: @escaping (Result<SMSSnapshot, Error>) -> Void) {
        let group = DispatchGroup()
        var messagesResult: Result<[SMSMessage], Error>?
        var statusResult: Result<SMSStatus, Error>?

        group.enter()
        fetch(path: "/api/sms", type: [SMSMessage].self) { result in
            messagesResult = result
            group.leave()
        }

        group.enter()
        fetch(path: "/api/sms/status", type: SMSStatus.self) { result in
            statusResult = result
            group.leave()
        }

        group.notify(queue: .global(qos: .userInitiated)) {
            switch messagesResult {
            case .success(let messages):
                completion(.success(SMSSnapshot(
                    messages: messages,
                    status: try? statusResult?.get()
                )))
            case .failure(let error):
                completion(.failure(error))
            case .none:
                completion(.failure(URLError(.unknown)))
            }
        }
    }

    func refreshSMS(completion: @escaping (Bool) -> Void) {
        post(path: "/api/sms/refresh", completion: completion)
    }

    func rebootModule(completion: @escaping (Bool) -> Void) {
        post(path: "/api/network/reboot-module", completion: completion)
    }

    func waitUntilAvailable(
        deadline: DispatchTime,
        completion: @escaping (Bool) -> Void
    ) {
        var request = URLRequest(url: baseURL)
        request.timeoutInterval = 1
        session.dataTask(with: request) { [weak self] _, response, _ in
            if (response as? HTTPURLResponse)?.statusCode != nil {
                completion(true)
            } else if .now() < deadline {
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                    self?.waitUntilAvailable(deadline: deadline, completion: completion)
                }
            } else {
                completion(false)
            }
        }.resume()
    }

    private func fetch<T: Decodable>(
        path: String,
        type: T.Type,
        completion: @escaping (Result<T, Error>) -> Void
    ) {
        let request = URLRequest(url: baseURL.appendingPathComponent(path))
        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(error))
                return
            }
            guard let http = response as? HTTPURLResponse,
                  http.statusCode == 200,
                  let data else {
                completion(.failure(URLError(.badServerResponse)))
                return
            }
            do {
                completion(.success(try JSONDecoder().decode(T.self, from: data)))
            } catch {
                completion(.failure(error))
            }
        }.resume()
    }

    private func post(path: String, completion: @escaping (Bool) -> Void) {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        session.dataTask(with: request) { _, response, _ in
            let statusCode = (response as? HTTPURLResponse)?.statusCode
            completion(statusCode.map { 200..<300 ~= $0 } ?? false)
        }.resume()
    }

    deinit {
        session.invalidateAndCancel()
    }
}
