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
