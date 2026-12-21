import AppKit
import Foundation

struct AppTrafficItem: Identifiable, Equatable {
    let id: String
    let name: String
    let rxBytesPerSec: UInt64
    let txBytesPerSec: UInt64
    let totalBytes: UInt64

    var totalRate: UInt64 { rxBytesPerSec + txBytesPerSec }
}

/// On-demand per-process network traffic monitor powered by macOS `/usr/bin/nettop -L 1`.
/// Uses bounded one-shot snapshots (so stdout always flushes cleanly at EOF with zero stdio pipe buffering stalls).
final class ProcessTrafficMonitor {
    var onUpdate: (([AppTrafficItem]) -> Void)?

    private struct RawProcessCounters {
        let name: String
        let rx: UInt64
        let tx: UInt64
    }

    private let queue = DispatchQueue(label: "dev.zeyaosiyu.NetXD.process-traffic", qos: .utility)
    private var isRunning = false
    private var currentProcess: Process?
    private var timer: DispatchSourceTimer?

    private var previousBatch: [Int32: RawProcessCounters] = [:]
    private var lastBatchDate: Date?
    private var friendlyNameCache: [Int32: String] = [:]

    deinit {
        stop()
    }

    func start() {
        queue.async { [weak self] in
            self?.startLocked()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    private func startLocked() {
        guard !isRunning else { return }
        isRunning = true
        previousBatch.removeAll()
        lastBatchDate = nil
        friendlyNameCache.removeAll()

        // Run first sample immediately so UI populates within ~0.5-1s, then every 2.5s.
        runOneShotSampleLocked()

        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2.5, repeating: 2.5, leeway: .milliseconds(300))
        t.setEventHandler { [weak self] in
            self?.runOneShotSampleLocked()
        }
        timer = t
        t.resume()
    }

    private func stopLocked() {
        isRunning = false
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
        if let proc = currentProcess, proc.isRunning {
            proc.terminate()
        }
        currentProcess = nil
        previousBatch.removeAll()
        lastBatchDate = nil
        friendlyNameCache.removeAll()
    }

    private func runOneShotSampleLocked() {
        guard isRunning, currentProcess == nil else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        proc.arguments = [
            "-P",
            "-L", "1",
            "-x",
            "-J", "bytes_in,bytes_out",
            "-t", "external"
        ]

        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        currentProcess = proc
        do {
            try proc.run()
        } catch {
            currentProcess = nil
            return
        }

        // Read all bytes until EOF (nettop -L 1 exits immediately after dumping one CSV snapshot).
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        if currentProcess === proc {
            currentProcess = nil
        }
        guard isRunning, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            return
        }

        parseAndPublishLocked(text)
    }

    private func parseAndPublishLocked(_ text: String) {
        var batch: [Int32: RawProcessCounters] = [:]

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  !line.hasPrefix(",bytes_in,"),
                  !line.hasPrefix("time,") else {
                continue
            }

            let parts = line.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }

            let procToken = String(parts[0])
            guard let dotIdx = procToken.lastIndex(of: ".") else { continue }
            let rawName = String(procToken[..<dotIdx]).trimmingCharacters(in: .whitespaces)
            let pidStr = String(procToken[procToken.index(after: dotIdx)...])
            guard !rawName.isEmpty,
                  let pid = Int32(pidStr),
                  let rx = UInt64(parts[1]),
                  let tx = UInt64(parts[2]) else {
                continue
            }

            let displayName = resolveFriendlyNameLocked(pid: pid, fallback: rawName)
            batch[pid] = RawProcessCounters(name: displayName, rx: rx, tx: tx)
        }

        guard !batch.isEmpty else { return }

        let now = Date()
        let elapsed = lastBatchDate.map { max(0.5, now.timeIntervalSince($0)) } ?? 2.5
        let hasBaseline = !previousBatch.isEmpty

        var byApp: [String: (rxRate: UInt64, txRate: UInt64, totalBytes: UInt64)] = [:]
        for (pid, cur) in batch {
            let total = cur.rx &+ cur.tx
            var rxRate: UInt64 = 0
            var txRate: UInt64 = 0
            if hasBaseline, let prev = previousBatch[pid] {
                let dRx = cur.rx >= prev.rx ? (cur.rx - prev.rx) : 0
                let dTx = cur.tx >= prev.tx ? (cur.tx - prev.tx) : 0
                rxRate = UInt64((Double(dRx) / elapsed).rounded())
                txRate = UInt64((Double(dTx) / elapsed).rounded())
            }

            if let existing = byApp[cur.name] {
                byApp[cur.name] = (
                    existing.rxRate &+ rxRate,
                    existing.txRate &+ txRate,
                    existing.totalBytes &+ total
                )
            } else {
                byApp[cur.name] = (rxRate, txRate, total)
            }
        }

        if friendlyNameCache.count > 128 {
            let livePIDs = Set(batch.keys)
            friendlyNameCache = friendlyNameCache.filter { livePIDs.contains($0.key) }
        }

        previousBatch = batch
        lastBatchDate = now

        let topItems = byApp
            .filter { $0.value.totalBytes > 0 || $0.value.rxRate > 0 || $0.value.txRate > 0 }
            .map { name, stats in
                AppTrafficItem(
                    id: name,
                    name: name,
                    rxBytesPerSec: stats.rxRate,
                    txBytesPerSec: stats.txRate,
                    totalBytes: stats.totalBytes
                )
            }
            .sorted { lhs, rhs in
                if lhs.totalRate != rhs.totalRate {
                    return lhs.totalRate > rhs.totalRate
                }
                if lhs.totalBytes != rhs.totalBytes {
                    return lhs.totalBytes > rhs.totalBytes
                }
                return lhs.name < rhs.name
            }
            .prefix(5)

        let published = Array(topItems)
        DispatchQueue.main.async { [weak self] in
            self?.onUpdate?(published)
        }
    }

    private func resolveFriendlyNameLocked(pid: Int32, fallback: String) -> String {
        if let cached = friendlyNameCache[pid] {
            return cached
        }
        var resolved = fallback
        if let app = NSRunningApplication(processIdentifier: pid),
           let localized = app.localizedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !localized.isEmpty {
            resolved = localized
        } else {
            resolved = Self.cleanHelperProcessName(fallback)
        }
        friendlyNameCache[pid] = resolved
        return resolved
    }

    private static func cleanHelperProcessName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.hasPrefix("google chrome") { return "Google Chrome" }
        if lower.hasPrefix("verge-mihomo") || lower.hasPrefix("clash") { return "Clash Verge" }
        if lower == "bird" || lower == "cloudd" { return "iCloud" }
        if lower == "nsurlsessiond" { return "系统后台下载" }
        return raw
    }
}
