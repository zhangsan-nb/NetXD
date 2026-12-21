import Darwin
import Foundation

enum TrafficScope: String, CaseIterable {
    case session
    case today
    case month

    var title: String {
        switch self {
        case .session: return "本次会话"
        case .today: return "今日累计"
        case .month: return "本月累计"
        }
    }

    var shortLabel: String {
        switch self {
        case .session: return "本次"
        case .today: return "今日"
        case .month: return "本月"
        }
    }

    var next: TrafficScope {
        switch self {
        case .session: return .today
        case .today: return .month
        case .month: return .session
        }
    }
}

struct TrafficSnapshot: Equatable {
    let sessionRx: Int64
    let sessionTx: Int64
    let todayRx: Int64
    let todayTx: Int64
    let monthRx: Int64
    let monthTx: Int64

    func bytes(for scope: TrafficScope) -> (rx: Int64, tx: Int64) {
        switch scope {
        case .session: return (sessionRx, sessionTx)
        case .today: return (todayRx, todayTx)
        case .month: return (monthRx, monthTx)
        }
    }
}

final class TrafficStatsStore {
    private struct PersistedData: Codable {
        var todayKey: String
        var todayRx: Int64
        var todayTx: Int64
        var monthKey: String
        var monthRx: Int64
        var monthTx: Int64
    }

    private let lock = NSLock()
    private let fileURL: URL
    private var persisted: PersistedData
    private var sessionRx: Int64 = 0
    private var sessionTx: Int64 = 0
    private var lastCounters: [String: (rx: UInt64, tx: UInt64)] = [:]
    private var isDirty = false
    private var lastFlushDate: Date = .distantPast

    init() {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("NetXD", isDirectory: true)
        self.fileURL = dir.appendingPathComponent("traffic_stats.json")

        let now = Date()
        let todayKey = Self.dayKey(for: now)
        let monthKey = Self.monthKey(for: now)
        if let loaded = Self.load(from: fileURL) {
            self.persisted = PersistedData(
                todayKey: todayKey,
                todayRx: loaded.todayKey == todayKey ? max(0, loaded.todayRx) : 0,
                todayTx: loaded.todayKey == todayKey ? max(0, loaded.todayTx) : 0,
                monthKey: monthKey,
                monthRx: loaded.monthKey == monthKey ? max(0, loaded.monthRx) : 0,
                monthTx: loaded.monthKey == monthKey ? max(0, loaded.monthTx) : 0
            )
        } else {
            self.persisted = PersistedData(
                todayKey: todayKey,
                todayRx: 0,
                todayTx: 0,
                monthKey: monthKey,
                monthRx: 0,
                monthTx: 0
            )
        }
    }

    /// Samples current kernel `if_data` byte counters for active cellular interfaces,
    /// safely accumulates deltas into session/today/month buckets, and returns a snapshot.
    func sample(interfaces: Set<String>) -> TrafficSnapshot {
        let sampled = Self.readInterfaceBytes(interfaces: interfaces)

        lock.lock()
        defer { lock.unlock() }

        rollOverDatesLocked(now: Date())

        for (iface, counters) in sampled {
            if let prev = lastCounters[iface],
               counters.rx >= prev.rx,
               counters.tx >= prev.tx {
                let deltaRx = Int64(clamping: counters.rx - prev.rx)
                let deltaTx = Int64(clamping: counters.tx - prev.tx)
                if deltaRx > 0 || deltaTx > 0 {
                    sessionRx += deltaRx
                    sessionTx += deltaTx
                    persisted.todayRx += deltaRx
                    persisted.todayTx += deltaTx
                    persisted.monthRx += deltaRx
                    persisted.monthTx += deltaTx
                    isDirty = true
                }
            }
            lastCounters[iface] = counters
        }

        // Prune vanished interfaces so a future re-mount starts fresh baseline cleanly.
        for existing in Array(lastCounters.keys) where sampled[existing] == nil {
            lastCounters.removeValue(forKey: existing)
        }

        flushIfNeededLocked(force: false)
        return snapshotLocked()
    }

    func currentSnapshot() -> TrafficSnapshot {
        lock.lock()
        defer { lock.unlock() }
        rollOverDatesLocked(now: Date())
        return snapshotLocked()
    }

    func resetCounters(scope: TrafficScope) -> TrafficSnapshot {
        lock.lock()
        defer { lock.unlock() }
        rollOverDatesLocked(now: Date())
        switch scope {
        case .session:
            sessionRx = 0
            sessionTx = 0
        case .today:
            persisted.todayRx = 0
            persisted.todayTx = 0
            isDirty = true
        case .month:
            persisted.todayRx = 0
            persisted.todayTx = 0
            persisted.monthRx = 0
            persisted.monthTx = 0
            isDirty = true
        }
        flushIfNeededLocked(force: true)
        return snapshotLocked()
    }

    func flushNow() {
        lock.lock()
        defer { lock.unlock() }
        flushIfNeededLocked(force: true)
    }

    // MARK: - Internals

    private func snapshotLocked() -> TrafficSnapshot {
        TrafficSnapshot(
            sessionRx: sessionRx,
            sessionTx: sessionTx,
            todayRx: persisted.todayRx,
            todayTx: persisted.todayTx,
            monthRx: persisted.monthRx,
            monthTx: persisted.monthTx
        )
    }

    private func rollOverDatesLocked(now: Date) {
        let todayKey = Self.dayKey(for: now)
        if persisted.todayKey != todayKey {
            persisted.todayKey = todayKey
            persisted.todayRx = 0
            persisted.todayTx = 0
            isDirty = true
        }
        let monthKey = Self.monthKey(for: now)
        if persisted.monthKey != monthKey {
            persisted.monthKey = monthKey
            persisted.monthRx = 0
            persisted.monthTx = 0
            isDirty = true
        }
    }

    private func flushIfNeededLocked(force: Bool) {
        guard isDirty else { return }
        let now = Date()
        guard force || now.timeIntervalSince(lastFlushDate) >= 30 else { return }
        Self.save(persisted, to: fileURL)
        isDirty = false
        lastFlushDate = now
    }

    private static func readInterfaceBytes(interfaces: Set<String>) -> [String: (rx: UInt64, tx: UInt64)] {
        guard !interfaces.isEmpty else { return [:] }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [:] }
        defer { freeifaddrs(first) }

        var result: [String: (rx: UInt64, tx: UInt64)] = [:]
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let name = String(cString: current.pointee.ifa_name)
            if interfaces.contains(name),
               current.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
               let rawData = current.pointee.ifa_data {
                let data = rawData.assumingMemoryBound(to: if_data.self).pointee
                result[name] = (UInt64(data.ifi_ibytes), UInt64(data.ifi_obytes))
            }
            ptr = current.pointee.ifa_next
        }
        return result
    }

    private static func dayKey(for date: Date) -> String {
        var t = time_t(date.timeIntervalSince1970)
        var local = tm()
        localtime_r(&t, &local)
        return String(format: "%04d-%02d-%02d", Int(local.tm_year) + 1900, Int(local.tm_mon) + 1, Int(local.tm_mday))
    }

    private static func monthKey(for date: Date) -> String {
        var t = time_t(date.timeIntervalSince1970)
        var local = tm()
        localtime_r(&t, &local)
        return String(format: "%04d-%02d", Int(local.tm_year) + 1900, Int(local.tm_mon) + 1)
    }

    private static func load(from url: URL) -> PersistedData? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedData.self, from: data)
    }

    private static func save(_ value: PersistedData, to url: URL) {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
