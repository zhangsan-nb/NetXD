import Darwin
import Foundation
import USBResetSupport

enum SIMPinStatus: Equatable {
    case ready
    case simPinRequired
    case simPukRequired
    case notInserted
    case unknown(String)

    var displayText: String {
        switch self {
        case .ready: return "已就绪"
        case .simPinRequired: return "需要 SIM PIN 解锁"
        case .simPukRequired: return "需要 PUK 码解锁"
        case .notInserted: return "未插入 SIM 卡"
        case .unknown(let raw): return raw.isEmpty ? "未知" : raw
        }
    }
}

struct ModemSnapshot {
    let moduleDetected: Bool
    let operatorName: String
    let networkMode: String
    let signalDBM: Int?
    let registration: String
    let simInserted: Bool
    let simPinStatus: SIMPinStatus
    let imei: String?
    let imsi: String?
    let iccid: String?
    let phoneNumber: String?
    let usbMode: Int?
    let receivedBytes: Int64?
    let transmittedBytes: Int64?
    let errorMessage: String?
}

struct SMSMessage: Codable, Identifiable, Equatable {
    let id: String
    let sender: String
    let content: String
    let timestamp: String
    let code: String?
    let isOutgoing: Bool?
    /// Pre-parsed once during construction/decoding (pure thread-safe, zero formatter overhead on render).
    let parsedDate: Date?

    private enum CodingKeys: String, CodingKey {
        case id, sender, content, timestamp, code, isOutgoing
    }

    init(
        id: String,
        sender: String,
        content: String,
        timestamp: String,
        code: String?,
        isOutgoing: Bool? = nil,
        parsedDate: Date? = nil
    ) {
        self.id = id
        self.sender = sender
        self.content = content
        self.timestamp = timestamp
        self.code = code
        self.isOutgoing = isOutgoing
        self.parsedDate = parsedDate ?? Self.parseISO8601ThreadSafe(timestamp)
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.sender = try c.decode(String.self, forKey: .sender)
        self.content = try c.decode(String.self, forKey: .content)
        self.timestamp = try c.decode(String.self, forKey: .timestamp)
        self.code = try c.decodeIfPresent(String.self, forKey: .code)
        self.isOutgoing = try c.decodeIfPresent(Bool.self, forKey: .isOutgoing)
        self.parsedDate = Self.parseISO8601ThreadSafe(self.timestamp)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(sender, forKey: .sender)
        try c.encode(content, forKey: .content)
        try c.encode(timestamp, forKey: .timestamp)
        try c.encodeIfPresent(code, forKey: .code)
        try c.encodeIfPresent(isOutgoing, forKey: .isOutgoing)
    }

    @MainActor
    var formattedTime: String {
        guard let date = parsedDate else {
            return timestamp.isEmpty ? "--" : timestamp
        }
        let delta = Date().timeIntervalSince(date)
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

    @MainActor
    private static let clockFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    @MainActor
    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    /// Pure thread-safe RFC3339/ISO8601 serializer (zero shared mutable DateFormatter).
    static func isoString(from date: Date) -> String {
        var t = time_t(date.timeIntervalSince1970)
        var utc = tm()
        gmtime_r(&t, &utc)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02dZ",
            Int(utc.tm_year) + 1900,
            Int(utc.tm_mon) + 1,
            Int(utc.tm_mday),
            Int(utc.tm_hour),
            Int(utc.tm_min),
            Int(utc.tm_sec)
        )
    }

    /// Pure thread-safe RFC3339/ISO8601 parser (~100x faster than ISO8601DateFormatter, zero locks).
    static func parseISO8601ThreadSafe(_ value: String) -> Date? {
        let bytes = Array(value.utf8)
        // Minimum: "YYYY-MM-DDTHH:MM:SSZ" (20 chars)
        guard bytes.count >= 20 else { return nil }
        func digits(_ start: Int, _ count: Int) -> Int? {
            guard start + count <= bytes.count else { return nil }
            var acc = 0
            for i in start ..< (start + count) {
                let b = bytes[i]
                guard b >= 48 && b <= 57 else { return nil }
                acc = acc * 10 + Int(b - 48)
            }
            return acc
        }

        guard let year = digits(0, 4),
              bytes[4] == 45,
              let month = digits(5, 2),
              bytes[7] == 45,
              let day = digits(8, 2),
              (bytes[10] == 84 || bytes[10] == 116 || bytes[10] == 32),
              let hour = digits(11, 2),
              bytes[13] == 58,
              let minute = digits(14, 2),
              bytes[16] == 58,
              let second = digits(17, 2) else {
            return nil
        }

        var idx = 19
        // Skip optional fractional seconds (.123456)
        if idx < bytes.count && bytes[idx] == 46 {
            idx += 1
            while idx < bytes.count && bytes[idx] >= 48 && bytes[idx] <= 57 {
                idx += 1
            }
        }

        var tzOffsetSeconds = 0
        if idx < bytes.count {
            let tzChar = bytes[idx]
            if tzChar == 90 || tzChar == 122 { // 'Z' / 'z'
                tzOffsetSeconds = 0
            } else if tzChar == 43 || tzChar == 45 { // '+' / '-'
                let sign = (tzChar == 43) ? 1 : -1
                guard let tzH = digits(idx + 1, 2) else { return nil }
                let minStart = (idx + 3 < bytes.count && bytes[idx + 3] == 58) ? idx + 4 : idx + 3
                let tzM = digits(minStart, 2) ?? 0
                tzOffsetSeconds = sign * (tzH * 3600 + tzM * 60)
            }
        }

        var comps = tm()
        comps.tm_year = Int32(year - 1900)
        comps.tm_mon = Int32(month - 1)
        comps.tm_mday = Int32(day)
        comps.tm_hour = Int32(hour)
        comps.tm_min = Int32(minute)
        comps.tm_sec = Int32(second)
        let utcSeconds = timegm(&comps)
        return Date(timeIntervalSince1970: TimeInterval(utcSeconds - tzOffsetSeconds))
    }
}

struct SMSStatus: Equatable {
    let count: Int
    let polling: Bool
    let pollIntervalSeconds: Int
    let autoCleanupME: Bool
    let lastPollError: String?
}

struct SMSSnapshot: Equatable {
    let messages: [SMSMessage]
    let status: SMSStatus?
    let newIncomingMessages: [SMSMessage]

    init(
        messages: [SMSMessage],
        status: SMSStatus?,
        newIncomingMessages: [SMSMessage] = []
    ) {
        self.messages = messages
        self.status = status
        self.newIncomingMessages = newIncomingMessages
    }
}

/// Pure native macOS IOKit USB AT modem service for DJI 1st-gen 4G (2ca3:4006 / EG25-G).
/// Zero dependency on DJOneHub, libusb, or external daemons.
final class NativeModemService {
    var onDevicePresenceChange: ((Bool) -> Void)?

    private struct SessionStaticInfo {
        let simReady: Bool
        let simPinStatus: SIMPinStatus
        let imei: String?
        let imsi: String?
        let iccid: String?
        let phoneNumber: String?
        let usbMode: Int?
    }

    private struct SMSMetaStore: Codable {
        var deletedIDs: [String] = []
        var otpReadAt: [String: TimeInterval] = [:]
    }

    private let queue = DispatchQueue(label: "dev.zeyaosiyu.NetXD.native-modem", qos: .userInitiated)
    private let handle: OpaquePointer?
    private var hotplugMonitor: OpaquePointer?
    private var responseBuffer = [CChar](repeating: 0, count: 65536)

    // Session-scoped static SIM/module cache (cleared on close/unplug/reboot/forceFull).
    private var staticCache: SessionStaticInfo?
    private var busyCooldownUntil: DispatchTime = .now()

    // Session traffic baseline tracked directly via macOS getifaddrs on the 4G interface.
    private var trafficBaseline: (iface: String, rx: UInt64, tx: UInt64)?

    // Cached SMS & deletion/OTP-read metadata persisted to Application Support.
    private var cachedMessages: [SMSMessage] = []
    private var smsMeta = SMSMetaStore()
    private var deletedIDSet: Set<String> = []
    private let cacheURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/NetXD", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sms_cache.json")
    }()
    private let metaURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/NetXD", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("sms_meta.json")
    }()

    init() {
        self.handle = netxd_modem_create()
        self.smsMeta = Self.loadMeta(from: metaURL)
        self.deletedIDSet = Set(smsMeta.deletedIDs)
        self.cachedMessages = Self.loadCache(from: cacheURL).filter { !deletedIDSet.contains($0.id) }
    }

    deinit {
        stopHotplugMonitoring()
        if let handle {
            netxd_modem_destroy(handle)
        }
    }

    func startHotplugMonitoring() {
        guard hotplugMonitor == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        hotplugMonitor = netxd_usb_hotplug_start({ rawContext, isPresent in
            guard let rawContext else { return }
            let service = Unmanaged<NativeModemService>.fromOpaque(rawContext).takeUnretainedValue()
            let present = isPresent != 0
            if !present {
                service.handleDeviceUnplugged()
            }
            DispatchQueue.main.async { [weak service] in
                service?.onDevicePresenceChange?(present)
            }
        }, context)
    }

    func stopHotplugMonitoring() {
        if let hotplugMonitor {
            netxd_usb_hotplug_stop(hotplugMonitor)
            self.hotplugMonitor = nil
        }
    }

    // MARK: - Public Async API

    func prepareForSleep() {
        queue.sync {
            closeSessionLocked()
        }
    }

    func cachedSMSSnapshot(completion: @escaping (SMSSnapshot) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = SMSSnapshot(
                messages: self.cachedMessages,
                status: SMSStatus(
                    count: self.cachedMessages.count,
                    polling: true,
                    pollIntervalSeconds: 8,
                    autoCleanupME: true,
                    lastPollError: nil
                )
            )
            DispatchQueue.main.async {
                completion(snapshot)
            }
        }
    }

    func fetchSnapshot(
        cellularInterfaces: Set<String>,
        forceFullRefresh: Bool = false,
        completion: @escaping (ModemSnapshot) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.readSnapshotSync(
                cellularInterfaces: cellularInterfaces,
                forceFullRefresh: forceFullRefresh
            )
            DispatchQueue.main.async {
                completion(snapshot)
            }
        }
    }

    func fetchCellularSignal(completion: @escaping (Int?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.ensureOpen(bypassBusyCooldown: false) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let dbm = self.readSignalDBMSync()
            DispatchQueue.main.async {
                completion(dbm)
            }
        }
    }

    func fetchServingCell(completion: @escaping (ServingCellInfo?, String?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.ensureOpen(bypassBusyCooldown: true) else {
                let err = self.lastErrorString()
                DispatchQueue.main.async {
                    completion(nil, err.isEmpty ? "未检测到 4G 模块" : err)
                }
                return
            }
            guard let resp = self.sendAT("AT+QENG=\"servingcell\"", timeoutMs: 2500) else {
                let err = self.lastErrorString()
                DispatchQueue.main.async {
                    completion(nil, err.isEmpty ? "读取基站信息失败" : err)
                }
                return
            }
            let info = Self.parseServingCell(resp)
            DispatchQueue.main.async {
                if let info {
                    completion(info, nil)
                } else {
                    completion(nil, "模块尚未驻留有效基站")
                }
            }
        }
    }

    func fetchSMS(
        userTriggered: Bool = false,
        autoDeleteReadOTPs: Bool = false,
        completion: @escaping (SMSSnapshot) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let snapshot = self.readSMSSync(
                userTriggered: userTriggered,
                autoDeleteReadOTPs: autoDeleteReadOTPs
            )
            DispatchQueue.main.async {
                completion(snapshot)
            }
        }
    }

    func deleteSMS(id: String, completion: @escaping (SMSSnapshot) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.recordDeletedIDsLocked([id])
            self.cachedMessages.removeAll { $0.id == id }
            self.smsMeta.otpReadAt.removeValue(forKey: id)
            Self.saveCache(self.cachedMessages, to: self.cacheURL)
            Self.saveMeta(self.smsMeta, to: self.metaURL)

            // Best-effort cleanup of read ME slots on the modem if already open.
            if let handle = self.handle, netxd_modem_is_open(handle) != 0 {
                _ = self.sendAT("AT+CMGD=1,1", timeoutMs: 1500)
            }

            let snapshot = SMSSnapshot(
                messages: self.cachedMessages,
                status: SMSStatus(
                    count: self.cachedMessages.count,
                    polling: true,
                    pollIntervalSeconds: 8,
                    autoCleanupME: true,
                    lastPollError: nil
                )
            )
            DispatchQueue.main.async {
                completion(snapshot)
            }
        }
    }

    func clearAllSMS(completion: @escaping (SMSSnapshot) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.recordDeletedIDsLocked(self.cachedMessages.map(\.id))
            self.cachedMessages.removeAll()
            self.smsMeta.otpReadAt.removeAll()
            Self.saveCache(self.cachedMessages, to: self.cacheURL)
            Self.saveMeta(self.smsMeta, to: self.metaURL)

            if let handle = self.handle, netxd_modem_is_open(handle) != 0 {
                _ = self.sendAT("AT+CMGD=1,1", timeoutMs: 2000)
            }

            let snapshot = SMSSnapshot(
                messages: [],
                status: SMSStatus(
                    count: 0,
                    polling: true,
                    pollIntervalSeconds: 8,
                    autoCleanupME: true,
                    lastPollError: nil
                )
            )
            DispatchQueue.main.async {
                completion(snapshot)
            }
        }
    }

    func markOTPRead(id: String) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.smsMeta.otpReadAt[id] == nil else { return }
            self.smsMeta.otpReadAt[id] = Date().timeIntervalSince1970
            Self.saveMeta(self.smsMeta, to: self.metaURL)
        }
    }

    func purgeExpiredReadOTPs(
        autoDeleteEnabled: Bool,
        completion: @escaping (SMSSnapshot) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            if autoDeleteEnabled {
                _ = self.purgeExpiredOTPsLocked()
            }
            let snapshot = SMSSnapshot(
                messages: self.cachedMessages,
                status: SMSStatus(
                    count: self.cachedMessages.count,
                    polling: true,
                    pollIntervalSeconds: 8,
                    autoCleanupME: true,
                    lastPollError: nil
                )
            )
            DispatchQueue.main.async {
                completion(snapshot)
            }
        }
    }

    func unlockSIMPIN(
        _ pin: String,
        completion: @escaping (Bool, String) -> Void
    ) {
        let cleaned = pin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4 ... 8).contains(cleaned.count), cleaned.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
            DispatchQueue.main.async {
                completion(false, "请输入 4–8 位数字 PIN 码")
            }
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            guard self.ensureOpen(bypassBusyCooldown: true) else {
                let err = self.lastErrorString()
                DispatchQueue.main.async {
                    completion(false, err.isEmpty ? "未检测到 4G 模块" : err)
                }
                return
            }
            guard let resp = self.sendAT("AT+CPIN=\"\(cleaned)\"", timeoutMs: 3000) else {
                DispatchQueue.main.async {
                    completion(false, "发送 SIM PIN 指令失败")
                }
                return
            }
            self.staticCache = nil
            if Self.isOK(resp) {
                DispatchQueue.main.async {
                    completion(true, "SIM 卡 PIN 已解锁")
                }
            } else {
                DispatchQueue.main.async {
                    completion(false, "PIN 码错误或解锁被拒绝")
                }
            }
        }
    }

    func sendSMS(
        to recipient: String,
        text: String,
        completion: @escaping (Bool, String) -> Void
    ) {
        let trimmedRecipient = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRecipient.isEmpty else {
            DispatchQueue.main.async { completion(false, "请输入收件人号码") }
            return
        }
        guard !trimmedText.isEmpty else {
            DispatchQueue.main.async { completion(false, "请输入短信内容") }
            return
        }

        queue.async { [weak self] in
            guard let self else { return }
            let result = self.sendSMSSync(to: trimmedRecipient, text: trimmedText)
            DispatchQueue.main.async {
                completion(result.succeeded, result.message)
            }
        }
    }

    func rebootModule(completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.ensureOpen(bypassBusyCooldown: true) else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let ok = self.sendAT("AT+CFUN=1,1", timeoutMs: 2500) != nil
            self.closeSessionLocked()
            DispatchQueue.main.async {
                completion(ok)
            }
        }
    }

    func switchToECMMode(completion: @escaping (Bool, String) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.ensureOpen(bypassBusyCooldown: true) else {
                let err = self.lastErrorString()
                DispatchQueue.main.async {
                    completion(false, err.isEmpty ? "未检测到 4G 模块" : err)
                }
                return
            }
            guard let resp = self.sendAT("AT+QCFG=\"usbnet\",1", timeoutMs: 2500),
                  Self.isOK(resp) else {
                DispatchQueue.main.async {
                    completion(false, "写入 ECM 上网模式失败")
                }
                return
            }
            _ = self.sendAT("AT+CFUN=1,1", timeoutMs: 2500)
            self.closeSessionLocked()
            DispatchQueue.main.async {
                completion(true, "已切换为 ECM 上网模式，模块正在重启…")
            }
        }
    }

    func fetchUSBModeForRecovery(completion: @escaping (Int?) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            if let cached = self.staticCache?.usbMode {
                DispatchQueue.main.async { completion(cached) }
                return
            }
            guard self.ensureOpen(bypassBusyCooldown: true) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let resp = self.sendAT("AT+QCFG=\"usbnet\"", timeoutMs: 1500) ?? ""
            let mode = Self.parseUSBNetMode(resp)
            DispatchQueue.main.async {
                completion(mode)
            }
        }
    }

    func waitUntilAvailable(
        deadline: DispatchTime,
        completion: @escaping (Bool) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            if self.ensureOpen(bypassBusyCooldown: true) {
                DispatchQueue.main.async { completion(true) }
                return
            }
            if .now() < deadline {
                self.queue.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.waitUntilAvailable(deadline: deadline, completion: completion)
                }
            } else {
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    // MARK: - Internal Serialized Operations

    private func handleDeviceUnplugged() {
        queue.async { [weak self] in
            self?.closeSessionLocked()
        }
    }

    private func closeSessionLocked() {
        if let handle {
            netxd_modem_close(handle)
        }
        staticCache = nil
        trafficBaseline = nil
    }

    private func ensureOpen(bypassBusyCooldown: Bool = false) -> Bool {
        guard let handle else { return false }
        if netxd_modem_is_open(handle) != 0 {
            return true
        }
        if !bypassBusyCooldown && .now() < busyCooldownUntil {
            return false
        }
        let status = netxd_modem_open(handle)
        if status == Int32(NETXD_MODEM_OK) {
            busyCooldownUntil = .now()
            return true
        }
        if status == Int32(NETXD_MODEM_BUSY) {
            busyCooldownUntil = .now() + .seconds(15)
        }
        staticCache = nil
        return false
    }

    private func lastErrorString() -> String {
        guard let handle, let cStr = netxd_modem_last_error(handle) else { return "" }
        return String(cString: cStr)
    }

    private func sendAT(_ command: String, timeoutMs: Int32 = 2000) -> String? {
        guard let handle, netxd_modem_is_open(handle) != 0 else { return nil }
        let capacity = responseBuffer.count
        let status: Int32 = responseBuffer.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return Int32(NETXD_MODEM_BUFFER_TOO_SMALL) }
            return netxd_modem_command(handle, command, timeoutMs, base, capacity)
        }
        guard status == Int32(NETXD_MODEM_OK) else {
            staticCache = nil
            return nil
        }
        return String(cString: responseBuffer)
    }

    private func readSnapshotSync(
        cellularInterfaces: Set<String>,
        forceFullRefresh: Bool
    ) -> ModemSnapshot {
        guard ensureOpen(bypassBusyCooldown: forceFullRefresh) else {
            trafficBaseline = nil
            return ModemSnapshot(
                moduleDetected: false,
                operatorName: "--",
                networkMode: "--",
                signalDBM: nil,
                registration: "--",
                simInserted: false,
                simPinStatus: .notInserted,
                imei: nil,
                imsi: nil,
                iccid: nil,
                phoneNumber: nil,
                usbMode: nil,
                receivedBytes: nil,
                transmittedBytes: nil,
                errorMessage: lastErrorString()
            )
        }

        // Reuse session-scoped static properties (CPIN / IMEI / IMSI / ICCID / CNUM / usbnet)
        // unless SIM wasn't ready yet or user explicitly hit Refresh (⌘R).
        let staticInfo: SessionStaticInfo
        if !forceFullRefresh, let cached = staticCache, cached.simReady {
            staticInfo = cached
        } else {
            let cpinResp = sendAT("AT+CPIN?", timeoutMs: 1500) ?? ""
            let simPinStatus = Self.parseCPINStatus(cpinResp)
            let simReady = (simPinStatus == .ready)

            var imei: String?
            if let gsnResp = sendAT("AT+GSN", timeoutMs: 1500) {
                imei = Self.parseNumericIdentifier(gsnResp, minLen: 14, maxLen: 17)
            }
            if imei == nil, let cgsnResp = sendAT("AT+CGSN", timeoutMs: 1500) {
                imei = Self.parseNumericIdentifier(cgsnResp, minLen: 14, maxLen: 17)
            }

            var imsi: String?
            var iccid: String?
            if simReady {
                if let cimiResp = sendAT("AT+CIMI", timeoutMs: 1500) {
                    imsi = Self.parseNumericIdentifier(cimiResp, minLen: 14, maxLen: 16)
                }
                if let qccidResp = sendAT("AT+QCCID", timeoutMs: 1500) {
                    iccid = Self.parseICCID(qccidResp)
                }
                if iccid == nil, let ccidResp = sendAT("AT+CCID", timeoutMs: 1500) {
                    iccid = Self.parseICCID(ccidResp)
                }
            }

            let cnumResp = simReady ? (sendAT("AT+CNUM", timeoutMs: 1500) ?? "") : ""
            let phoneNumber = Self.parseSubscriberNumber(cnumResp)

            let usbNetResp = sendAT("AT+QCFG=\"usbnet\"", timeoutMs: 1500) ?? ""
            let usbMode = Self.parseUSBNetMode(usbNetResp)

            let fresh = SessionStaticInfo(
                simReady: simReady,
                simPinStatus: simPinStatus,
                imei: imei,
                imsi: imsi,
                iccid: iccid,
                phoneNumber: phoneNumber,
                usbMode: usbMode
            )
            staticCache = fresh
            staticInfo = fresh
        }

        // Dynamic queries only (fast!)
        let qcsqResp = sendAT("AT+QCSQ", timeoutMs: 1500)
        var signalDBM = qcsqResp.flatMap { Self.parseQCSQ($0)?.dbm }
        var tech = qcsqResp.flatMap { Self.parseQCSQ($0)?.technology }
        if signalDBM == nil, let csqResp = sendAT("AT+CSQ", timeoutMs: 1500) {
            signalDBM = Self.parseCSQ(csqResp)
        }

        let copsResp = sendAT("AT+COPS?", timeoutMs: 1500) ?? ""
        let cops = Self.parseOperator(copsResp)

        if let qnwResp = sendAT("AT+QNWINFO", timeoutMs: 1500),
           let qnwMode = Self.parseQNWINFO(qnwResp) {
            tech = qnwMode
        } else if tech == nil {
            tech = cops.technology
        }

        let ceregResp = sendAT("AT+CEREG?", timeoutMs: 1500) ?? ""
        var registration = Self.parseRegistration(ceregResp)
        if registration == "--", let cregResp = sendAT("AT+CREG?", timeoutMs: 1500) {
            registration = Self.parseRegistration(cregResp)
        }

        let traffic = sampleCellularSessionTraffic(interfaces: cellularInterfaces)

        return ModemSnapshot(
            moduleDetected: true,
            operatorName: cops.name ?? "--",
            networkMode: tech ?? (staticInfo.simReady ? "LTE" : "--"),
            signalDBM: signalDBM,
            registration: registration,
            simInserted: staticInfo.simReady || staticInfo.simPinStatus == .simPinRequired || staticInfo.simPinStatus == .simPukRequired,
            simPinStatus: staticInfo.simPinStatus,
            imei: staticInfo.imei,
            imsi: staticInfo.imsi,
            iccid: staticInfo.iccid,
            phoneNumber: staticInfo.phoneNumber,
            usbMode: staticInfo.usbMode,
            receivedBytes: traffic?.rx,
            transmittedBytes: traffic?.tx,
            errorMessage: nil
        )
    }

    private func readSignalDBMSync() -> Int? {
        if let qcsq = sendAT("AT+QCSQ", timeoutMs: 1500),
           let parsed = Self.parseQCSQ(qcsq) {
            return parsed.dbm
        }
        if let csq = sendAT("AT+CSQ", timeoutMs: 1500) {
            return Self.parseCSQ(csq)
        }
        return nil
    }

    private func readSMSSync(userTriggered: Bool, autoDeleteReadOTPs: Bool) -> SMSSnapshot {
        if autoDeleteReadOTPs {
            _ = purgeExpiredOTPsLocked()
        }

        guard ensureOpen(bypassBusyCooldown: userTriggered) else {
            return SMSSnapshot(
                messages: cachedMessages,
                status: SMSStatus(
                    count: cachedMessages.count,
                    polling: false,
                    pollIntervalSeconds: 8,
                    autoCleanupME: true,
                    lastPollError: lastErrorString()
                )
            )
        }

        _ = sendAT("AT+CMGF=0", timeoutMs: 1500)
        _ = sendAT("AT+CPMS=\"ME\",\"ME\",\"ME\"", timeoutMs: 1500)

        guard let cmglResp = sendAT("AT+CMGL=4", timeoutMs: 4000) else {
            return SMSSnapshot(
                messages: cachedMessages,
                status: SMSStatus(
                    count: cachedMessages.count,
                    polling: true,
                    pollIntervalSeconds: 8,
                    autoCleanupME: true,
                    lastPollError: lastErrorString()
                )
            )
        }

        let storedPDUs = Self.parseCMGL(cmglResp)
        let decoded = NativeSMSPDUDecoder.decodeBatch(storedPDUs)

        let existingIDs = Set(cachedMessages.map(\.id))
        var byID: [String: SMSMessage] = Dictionary(
            uniqueKeysWithValues: cachedMessages.map { ($0.id, $0) }
        )
        var newIncoming: [SMSMessage] = []
        for msg in decoded where !deletedIDSet.contains(msg.id) {
            if !existingIDs.contains(msg.id) && msg.isOutgoing != true {
                newIncoming.append(msg)
            }
            byID[msg.id] = msg
        }
        let merged = byID.values.sorted { lhs, rhs in
            if let l = lhs.parsedDate, let r = rhs.parsedDate, l != r {
                return l > r
            }
            return lhs.timestamp > rhs.timestamp
        }
        let capped = Array(merged.prefix(200))
        if capped != cachedMessages {
            cachedMessages = capped
            Self.saveCache(capped, to: cacheURL)
        }

        // Auto-clean ME storage if > 15 messages are stored on the modem so slots never fill up.
        if storedPDUs.count > 15 {
            let indicesToDelete = storedPDUs
                .sorted { $0.index < $1.index }
                .prefix(storedPDUs.count - 10)
                .map(\.index)
            for idx in indicesToDelete {
                _ = sendAT("AT+CMGD=\(idx)", timeoutMs: 1500)
            }
        }

        return SMSSnapshot(
            messages: cachedMessages,
            status: SMSStatus(
                count: cachedMessages.count,
                polling: true,
                pollIntervalSeconds: 8,
                autoCleanupME: true,
                lastPollError: nil
            ),
            newIncomingMessages: newIncoming
        )
    }

    private func recordDeletedIDsLocked(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        var changed = false
        for id in ids where !deletedIDSet.contains(id) {
            deletedIDSet.insert(id)
            smsMeta.deletedIDs.append(id)
            changed = true
        }
        if smsMeta.deletedIDs.count > 500 {
            let trimmed = Array(smsMeta.deletedIDs.suffix(500))
            smsMeta.deletedIDs = trimmed
            deletedIDSet = Set(trimmed)
            changed = true
        }
        if changed {
            Self.saveMeta(smsMeta, to: metaURL)
        }
    }

    @discardableResult
    private func purgeExpiredOTPsLocked() -> Bool {
        let cutoff = Date().timeIntervalSince1970 - 30 * 60
        let expiredIDs = cachedMessages.compactMap { msg -> String? in
            guard msg.code != nil,
                  let readAt = smsMeta.otpReadAt[msg.id],
                  readAt <= cutoff else {
                return nil
            }
            return msg.id
        }
        guard !expiredIDs.isEmpty else { return false }
        let expiredSet = Set(expiredIDs)
        recordDeletedIDsLocked(expiredIDs)
        cachedMessages.removeAll { expiredSet.contains($0.id) }
        for id in expiredIDs {
            smsMeta.otpReadAt.removeValue(forKey: id)
        }
        Self.saveCache(cachedMessages, to: cacheURL)
        Self.saveMeta(smsMeta, to: metaURL)
        return true
    }

    // MARK: - Native Local Interface Traffic Counter

    private func sampleCellularSessionTraffic(interfaces: Set<String>) -> (rx: Int64, tx: Int64)? {
        guard !interfaces.isEmpty else { return nil }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }

        var chosen: (iface: String, rx: UInt64, tx: UInt64)?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let name = String(cString: current.pointee.ifa_name)
            if interfaces.contains(name),
               current.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
               let rawData = current.pointee.ifa_data {
                let data = rawData.assumingMemoryBound(to: if_data.self).pointee
                let rx = UInt64(data.ifi_ibytes)
                let tx = UInt64(data.ifi_obytes)
                if chosen == nil || (rx + tx) > (chosen!.rx + chosen!.tx) {
                    chosen = (name, rx, tx)
                }
            }
            ptr = current.pointee.ifa_next
        }

        guard let current = chosen else { return nil }
        if let base = trafficBaseline,
           base.iface == current.iface,
           current.rx >= base.rx,
           current.tx >= base.tx {
            return (Int64(current.rx - base.rx), Int64(current.tx - base.tx))
        }
        trafficBaseline = current
        return (0, 0)
    }

    // MARK: - Cache Persistence

    private static func loadCache(from url: URL) -> [SMSMessage] {
        guard let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([SMSMessage].self, from: data) else {
            return []
        }
        return items
    }

    private static func saveCache(_ messages: [SMSMessage], to url: URL) {
        guard let data = try? JSONEncoder().encode(messages) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func loadMeta(from url: URL) -> SMSMetaStore {
        guard let data = try? Data(contentsOf: url),
              let meta = try? JSONDecoder().decode(SMSMetaStore.self, from: data) else {
            return SMSMetaStore()
        }
        return meta
    }

    private static func saveMeta(_ meta: SMSMetaStore, to url: URL) {
        guard let data = try? JSONEncoder().encode(meta) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private static func parseCPINStatus(_ response: String) -> SIMPinStatus {
        let upper = response.uppercased()
        if upper.contains("+CPIN: READY") {
            return .ready
        }
        if upper.contains("SIM PIN") {
            return .simPinRequired
        }
        if upper.contains("SIM PUK") {
            return .simPukRequired
        }
        if upper.contains("NOT INSERTED") || upper.contains("CME ERROR: 10") || upper.contains("ERROR") {
            return .notInserted
        }
        for line in normalizedLines(response) where line.uppercased().hasPrefix("+CPIN:") {
            let val = String(line.dropFirst("+CPIN:".count)).trimmingCharacters(in: .whitespaces)
            return .unknown(val)
        }
        return .notInserted
    }

    private static func parseNumericIdentifier(_ response: String, minLen: Int, maxLen: Int) -> String? {
        for line in normalizedLines(response) {
            let upper = line.uppercased()
            if upper == "OK" || upper.hasPrefix("AT+") || upper.contains("ERROR") {
                continue
            }
            let digits = line.filter { $0 >= "0" && $0 <= "9" }
            if (minLen ... maxLen).contains(digits.count) {
                return digits
            }
        }
        return nil
    }

    // MARK: - AT Parsers

    private static func isOK(_ response: String) -> Bool {
        normalizedLines(response).contains("OK")
    }

    private static func normalizedLines(_ response: String) -> [String] {
        response
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func splitCSV(_ payload: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        for ch in payload {
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
            } else if ch == "," && !inQuotes {
                result.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        result.append(current.trimmingCharacters(in: .whitespaces))
        return result
    }

    private static func unquote(_ s: String) -> String {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\""), trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    private static func parseQCSQ(_ response: String) -> (dbm: Int, technology: String)? {
        guard let line = normalizedLines(response).first(where: { $0.hasPrefix("+QCSQ:") }) else {
            return nil
        }
        let fields = splitCSV(String(line.dropFirst("+QCSQ:".count)))
        guard fields.count >= 2 else { return nil }
        let tech = unquote(fields[0]).uppercased()
        let nums = fields.dropFirst().compactMap { Int($0) }
        guard let rssi = nums.first, rssi != -125, rssi < 0 else { return nil }
        if tech.contains("LTE"), nums.count >= 2, (-140 ... -44).contains(nums[1]) {
            return (nums[1], tech)
        }
        return (rssi, tech)
    }

    private static func parseCSQ(_ response: String) -> Int? {
        guard let line = normalizedLines(response).first(where: { $0.hasPrefix("+CSQ:") }) else {
            return nil
        }
        let payload = String(line.dropFirst("+CSQ:".count))
        guard let first = payload.split(separator: ",").first,
              let rssi = Int(first.trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        if (0 ... 31).contains(rssi) { return -113 + 2 * rssi }
        if (100 ... 191).contains(rssi) { return rssi - 216 }
        return nil
    }

    private static func parseOperator(_ response: String) -> (name: String?, technology: String?) {
        guard let line = normalizedLines(response).first(where: { $0.hasPrefix("+COPS:") }) else {
            return (nil, nil)
        }
        let fields = splitCSV(String(line.dropFirst("+COPS:".count)))
        let rawName = fields.count > 2 ? unquote(fields[2]) : ""
        let techCode = fields.count > 3 ? Int(fields[3]) : nil
        let tech: String? = switch techCode {
        case 7: "LTE"
        case 2, 4, 5, 6: "3G"
        case 0, 1, 3: "2G"
        default: nil
        }
        return (rawName.isEmpty ? nil : rawName, tech)
    }

    private static func parseQNWINFO(_ response: String) -> String? {
        guard let line = normalizedLines(response).first(where: { $0.hasPrefix("+QNWINFO:") }) else {
            return nil
        }
        let fields = splitCSV(String(line.dropFirst("+QNWINFO:".count)))
        guard let first = fields.first else { return nil }
        let mode = unquote(first)
        guard !mode.isEmpty, mode.uppercased() != "NO SERVICE" else { return nil }
        return mode
    }

    private static func parseRegistration(_ response: String) -> String {
        for line in normalizedLines(response) where line.hasPrefix("+CEREG:") || line.hasPrefix("+CREG:") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let fields = splitCSV(String(line[line.index(after: colon)...]))
            let statStr = fields.count >= 2 ? fields[1] : fields.first
            guard let stat = statStr.flatMap({ Int($0) }) else { continue }
            switch stat {
            case 1: return "已注册"
            case 5: return "已注册（漫游）"
            case 2: return "搜索中"
            case 3: return "注册被拒"
            case 0, 4: return "未注册"
            default: continue
            }
        }
        return "--"
    }

    private func sendSMSSync(to recipient: String, text: String) -> (succeeded: Bool, message: String) {
        guard ensureOpen(bypassBusyCooldown: true), let handle else {
            let err = lastErrorString()
            return (false, err.isEmpty ? "未检测到 4G 模块" : err)
        }

        guard let parts = NativeSMSPDUEncoder.encode(recipient: recipient, text: text), !parts.isEmpty else {
            return (false, "收件人号码格式无效")
        }

        _ = sendAT("AT+CMGF=0", timeoutMs: 1500)

        let capacity = responseBuffer.count
        for (index, part) in parts.enumerated() {
            let status: Int32 = responseBuffer.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return Int32(NETXD_MODEM_BUFFER_TOO_SMALL) }
                return netxd_modem_send_sms_pdu(
                    handle,
                    Int32(part.tpduLength),
                    part.pduHex,
                    18000,
                    base,
                    capacity
                )
            }
            let reply = String(cString: responseBuffer)
            if status != NETXD_MODEM_OK || !Self.isOK(reply) {
                let errText = Self.extractCMSError(reply) ?? lastErrorString()
                let suffix = parts.count > 1 ? "（第 \(index + 1)/\(parts.count) 段）" : ""
                return (false, errText.isEmpty ? "发送失败\(suffix)" : "发送失败：\(errText)\(suffix)")
            }
        }

        // Persist sent message locally so user sees it immediately in the list.
        let nowISO = SMSMessage.isoString(from: Date())
        let sent = SMSMessage(
            id: "out|\(nowISO)|\(recipient)|\(UUID().uuidString.prefix(8))",
            sender: recipient,
            content: text,
            timestamp: nowISO,
            code: nil,
            isOutgoing: true
        )
        cachedMessages.insert(sent, at: 0)
        if cachedMessages.count > 200 {
            cachedMessages = Array(cachedMessages.prefix(200))
        }
        Self.saveCache(cachedMessages, to: cacheURL)
        return (true, parts.count > 1 ? "已发送长短信（\(parts.count) 段）" : "短信已发送")
    }

    private static func extractCMSError(_ response: String) -> String? {
        for line in normalizedLines(response) {
            if line.hasPrefix("+CMS ERROR:") || line.hasPrefix("+CME ERROR:") {
                return line
            }
        }
        return nil
    }

    private static func parseICCID(_ response: String) -> String? {
        for line in normalizedLines(response) {
            let upper = line.uppercased()
            let candidate: String
            if upper.hasPrefix("+QCCID:") {
                candidate = String(line.dropFirst("+QCCID:".count))
            } else if upper.hasPrefix("+CCID:") {
                candidate = String(line.dropFirst("+CCID:".count))
            } else {
                candidate = line
            }
            let digits = unquote(candidate).filter { $0 >= "0" && $0 <= "9" }
            if (15 ... 24).contains(digits.count) {
                return digits
            }
        }
        return nil
    }

    private static func parseSubscriberNumber(_ response: String) -> String? {
        for line in normalizedLines(response) where line.uppercased().hasPrefix("+CNUM:") {
            let fields = splitCSV(String(line.dropFirst("+CNUM:".count)))
            guard fields.count >= 2 else { continue }
            let raw = unquote(fields[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            let digits = raw.filter { $0 >= "0" && $0 <= "9" }
            guard (5 ... 20).contains(digits.count) else { continue }
            let ton = fields.count > 2 ? Int(fields[2].trimmingCharacters(in: .whitespaces)) : nil
            if raw.hasPrefix("+") || ton == 145 {
                return "+\(digits)"
            }
            return digits
        }
        return nil
    }

    private static func parseUSBNetMode(_ response: String) -> Int? {
        guard let line = normalizedLines(response).first(where: {
            $0.uppercased().contains("+QCFG:") && $0.lowercased().contains("usbnet")
        }) else {
            return nil
        }
        let fields = splitCSV(line)
        return fields.last.flatMap { Int($0) }
    }

    static func parseServingCell(_ response: String) -> ServingCellInfo? {
        for line in normalizedLines(response) where line.uppercased().hasPrefix("+QENG:") {
            let body = String(line.dropFirst("+QENG:".count))
            let fields = splitCSV(body).map { unquote($0) }
            guard fields.count >= 7,
                  fields[0].lowercased() == "servingcell" else {
                continue
            }

            let rat = fields[2].uppercased()
            switch rat {
            case "LTE":
                // +QENG: "servingcell","<state>","LTE","<is_tdd>",<mcc>,<mnc>,<cellid_hex>,<pcid>,<earfcn>,<band>,<ul_bw>,<dl_bw>,<tac_hex>,...
                guard fields.count >= 13,
                      let mcc = Int(fields[4]),
                      let mnc = Int(fields[5]),
                      let cellID = Int(fields[6], radix: 16),
                      let tac = Int(fields[12], radix: 16),
                      mcc > 0, cellID > 0, tac > 0 else {
                    continue
                }
                return ServingCellInfo(radioType: "lte", mcc: mcc, mnc: mnc, tac: tac, cellID: cellID)

            case "WCDMA", "TDSCDMA":
                // +QENG: "servingcell","<state>","WCDMA",<mcc>,<mnc>,<lac_hex>,<cellid_hex>,...
                guard fields.count >= 7,
                      let mcc = Int(fields[3]),
                      let mnc = Int(fields[4]),
                      let lac = Int(fields[5], radix: 16),
                      let cellID = Int(fields[6], radix: 16),
                      mcc > 0, cellID > 0, lac > 0 else {
                    continue
                }
                return ServingCellInfo(radioType: "wcdma", mcc: mcc, mnc: mnc, tac: lac, cellID: cellID)

            case "GSM":
                // +QENG: "servingcell","<state>","GSM",<mcc>,<mnc>,<lac_hex>,<cellid_hex>,...
                guard fields.count >= 7,
                      let mcc = Int(fields[3]),
                      let mnc = Int(fields[4]),
                      let lac = Int(fields[5], radix: 16),
                      let cellID = Int(fields[6], radix: 16),
                      mcc > 0, cellID > 0, lac > 0 else {
                    continue
                }
                return ServingCellInfo(radioType: "gsm", mcc: mcc, mnc: mnc, tac: lac, cellID: cellID)

            default:
                continue
            }
        }
        return nil
    }

    fileprivate struct StoredPDU {
        let index: Int
        let hex: String
    }

    private static func parseCMGL(_ response: String) -> [StoredPDU] {
        let lines = normalizedLines(response)
        var result: [StoredPDU] = []
        var i = 0
        while i < lines.count {
            let line = lines[i]
            guard line.hasPrefix("+CMGL:") else {
                i += 1
                continue
            }
            let fields = splitCSV(String(line.dropFirst("+CMGL:".count)))
            guard let first = fields.first, let index = Int(first) else {
                i += 1
                continue
            }
            if i + 1 < lines.count {
                let candidate = lines[i + 1]
                if candidate.count >= 16,
                   candidate.count % 2 == 0,
                   candidate.allSatisfy({ $0.isHexDigit }) {
                    result.append(StoredPDU(index: index, hex: candidate))
                    i += 2
                    continue
                }
            }
            i += 1
        }
        return result
    }
}

// MARK: - Native SMS PDU Decoder (GSM 7-bit / UCS-2 / UDH Concatenation + OTP Extraction)

private enum NativeSMSPDUDecoder {
    private struct DecodedPart {
        let sender: String
        let text: String
        let date: Date?
        let concatRef: Int?
        let concatTotal: Int
        let concatSeq: Int
    }

    static func decodeBatch(_ pdus: [NativeModemService.StoredPDU]) -> [SMSMessage] {
        var singles: [SMSMessage] = []
        var groups: [String: [DecodedPart]] = [:]

        for item in pdus {
            guard let part = decodePDU(hex: item.hex) else { continue }
            if let ref = part.concatRef, part.concatTotal > 1 {
                let key = "\(part.sender)|\(ref)|\(part.concatTotal)"
                groups[key, default: []].append(part)
            } else {
                let ts = part.date.map { SMSMessage.isoString(from: $0) } ?? ""
                let code = extractVerificationCode(from: part.text)
                let id = "\(ts)|\(part.sender)|\(part.text.prefix(48))"
                singles.append(SMSMessage(
                    id: id,
                    sender: part.sender,
                    content: part.text,
                    timestamp: ts,
                    code: code
                ))
            }
        }

        for (_, parts) in groups {
            let ordered = parts.sorted { $0.concatSeq < $1.concatSeq }
            guard let first = ordered.first else { continue }
            let combined = ordered.map(\.text).joined()
            let ts = (ordered.compactMap(\.date).max() ?? first.date).map { SMSMessage.isoString(from: $0) } ?? ""
            let code = extractVerificationCode(from: combined)
            let id = "\(ts)|\(first.sender)|\(combined.prefix(48))"
            singles.append(SMSMessage(
                id: id,
                sender: first.sender,
                content: combined,
                timestamp: ts,
                code: code
            ))
        }

        return singles
    }

    private static func decodePDU(hex: String) -> DecodedPart? {
        guard let bytes = hexToBytes(hex), bytes.count >= 12 else { return nil }
        var pos = 0

        // 1. Skip SMSC address
        let smscLen = Int(bytes[pos])
        pos += 1 + smscLen
        guard pos < bytes.count else { return nil }

        // 2. PDU-Type (only decode SMS-DELIVER: MTI bits 0..1 == 0)
        let firstOctet = bytes[pos]
        pos += 1
        guard (firstOctet & 0x03) == 0 else { return nil }
        let hasUDH = (firstOctet & 0x40) != 0

        // 3. Originating Address (sender)
        guard pos + 2 <= bytes.count else { return nil }
        let oaDigits = Int(bytes[pos])
        let oaType = bytes[pos + 1]
        pos += 2
        let oaByteLen = (oaDigits + 1) / 2
        guard pos + oaByteLen <= bytes.count else { return nil }
        let oaBytes = Array(bytes[pos ..< pos + oaByteLen])
        pos += oaByteLen

        let sender = decodeSender(bytes: oaBytes, digitCount: oaDigits, typeOfAddress: oaType)

        // 4. PID & DCS
        guard pos + 2 <= bytes.count else { return nil }
        let dcs = bytes[pos + 1]
        pos += 2

        // 5. SCTS (7 bytes)
        guard pos + 7 <= bytes.count else { return nil }
        let sctsBytes = Array(bytes[pos ..< pos + 7])
        pos += 7
        let date = decodeSCTS(sctsBytes)

        // 6. UDL & UD
        guard pos < bytes.count else { return nil }
        let udl = Int(bytes[pos])
        pos += 1
        let udBytes = Array(bytes[pos...])

        let encoding = dcsEncoding(dcs)
        var udhBytesCount = 0
        var concatRef: Int?
        var concatTotal = 1
        var concatSeq = 1

        if hasUDH, let udhl = udBytes.first, Int(udhl) + 1 <= udBytes.count {
            udhBytesCount = Int(udhl) + 1
            var u = 1
            while u + 1 < udhBytesCount {
                let iei = udBytes[u]
                let iedl = Int(udBytes[u + 1])
                if u + 2 + iedl > udhBytesCount { break }
                if iei == 0x00 && iedl == 3 {
                    concatRef = Int(udBytes[u + 2])
                    concatTotal = Int(udBytes[u + 3])
                    concatSeq = Int(udBytes[u + 4])
                } else if iei == 0x08 && iedl == 4 {
                    concatRef = (Int(udBytes[u + 2]) << 8) | Int(udBytes[u + 3])
                    concatTotal = Int(udBytes[u + 4])
                    concatSeq = Int(udBytes[u + 5])
                }
                u += 2 + iedl
            }
        }

        let text: String
        switch encoding {
        case .ucs2:
            let payload = udhBytesCount < udBytes.count ? Array(udBytes[udhBytesCount...]) : []
            text = String(bytes: payload, encoding: .utf16BigEndian) ?? ""
        case .eightBit:
            let payload = udhBytesCount < udBytes.count ? Array(udBytes[udhBytesCount...]) : []
            text = String(bytes: payload, encoding: .utf8) ?? String(bytes: payload, encoding: .isoLatin1) ?? ""
        case .gsm7:
            let skipSeptets = udhBytesCount > 0 ? ((udhBytesCount * 8) + 6) / 7 : 0
            text = decodeGSM7(bytes: udBytes, totalSeptets: udl, skipSeptets: skipSeptets)
        }

        return DecodedPart(
            sender: sender.isEmpty ? "未知号码" : sender,
            text: text,
            date: date,
            concatRef: concatRef,
            concatTotal: concatTotal,
            concatSeq: concatSeq
        )
    }

    private enum SMSEncoding { case gsm7, eightBit, ucs2 }

    private static func dcsEncoding(_ dcs: UInt8) -> SMSEncoding {
        if (dcs & 0xC0) == 0x00 || (dcs & 0xF0) == 0xF0 {
            switch (dcs >> 2) & 0x03 {
            case 0x02: return .ucs2
            case 0x01: return .eightBit
            default: return .gsm7
            }
        }
        return .gsm7
    }

    private static func decodeSender(bytes: [UInt8], digitCount: Int, typeOfAddress: UInt8) -> String {
        let ton = (typeOfAddress >> 4) & 0x07
        if ton == 0x05 {
            // Alphanumeric sender (GSM 7-bit packed)
            let septets = (digitCount * 4) / 7
            return decodeGSM7(bytes: bytes, totalSeptets: septets, skipSeptets: 0)
        }
        var digits = ""
        for b in bytes {
            let low = b & 0x0F
            let high = (b >> 4) & 0x0F
            if low <= 9 { digits.append(String(low)) }
            if high <= 9 { digits.append(String(high)) }
        }
        if ton == 0x01 && !digits.isEmpty {
            return "+\(digits)"
        }
        return digits
    }

    private static func decodeSCTS(_ bytes: [UInt8]) -> Date? {
        guard bytes.count == 7 else { return nil }
        func bcd(_ b: UInt8) -> Int {
            Int(b & 0x0F) * 10 + Int((b >> 4) & 0x0F)
        }
        let year = 2000 + bcd(bytes[0])
        let month = bcd(bytes[1])
        let day = bcd(bytes[2])
        let hour = bcd(bytes[3])
        let minute = bcd(bytes[4])
        let second = bcd(bytes[5])

        let tzRaw = bytes[6]
        let tzSign = (tzRaw & 0x08) != 0 ? -1 : 1
        let tzQuarters = Int(tzRaw & 0x07) * 10 + Int((tzRaw >> 4) & 0x0F)
        let tzSeconds = tzSign * tzQuarters * 15 * 60

        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: tzSeconds)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return comps.date
    }

    private static func decodeGSM7(bytes: [UInt8], totalSeptets: Int, skipSeptets: Int) -> String {
        var result = ""
        var escaped = false
        for i in skipSeptets ..< totalSeptets {
            let bitOffset = i * 7
            let byteIndex = bitOffset / 8
            let bitShift = bitOffset % 8
            guard byteIndex < bytes.count else { break }
            var code = Int((bytes[byteIndex] >> bitShift) & 0x7F)
            if bitShift > 1 && byteIndex + 1 < bytes.count {
                code |= Int(bytes[byteIndex + 1]) << (8 - bitShift)
                code &= 0x7F
            }
            if escaped {
                escaped = false
                result.append(gsm7ExtensionChar(code))
            } else if code == 0x1B {
                escaped = true
            } else {
                result.append(gsm7DefaultChar(code))
            }
        }
        return result
    }

    private static let gsm7Table: [Character] = Array(
        "@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞ\u{001B}ÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà"
    )

    private static func gsm7DefaultChar(_ code: Int) -> Character {
        (0 ..< gsm7Table.count).contains(code) ? gsm7Table[code] : " "
    }

    private static func gsm7ExtensionChar(_ code: Int) -> Character {
        switch code {
        case 0x14: return "^"
        case 0x28: return "{"
        case 0x29: return "}"
        case 0x2F: return "\\"
        case 0x3C: return "["
        case 0x3D: return "~"
        case 0x3E: return "]"
        case 0x40: return "|"
        case 0x65: return "€"
        default: return " "
        }
    }

    private static func hexToBytes(_ hex: String) -> [UInt8]? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            guard next <= hex.endIndex, let b = UInt8(hex[idx ..< next], radix: 16) else {
                return nil
            }
            bytes.append(b)
            idx = next
        }
        return bytes
    }

    private static func extractVerificationCode(from text: String) -> String? {
        let lower = text.lowercased()
        let keywords = ["验证码", "校验码", "动态码", "确认码", "安全码", "验证代码", "code", "otp", "passcode", "pin"]
        guard keywords.contains(where: { lower.contains($0) }) else { return nil }

        let pattern = #"(?<!\d)(\d{4,8})(?!\d)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)
        for match in matches {
            if let r = Range(match.range(at: 1), in: text) {
                let candidate = String(text[r])
                // Skip obvious 4-digit years like 2026 if there's another match
                if candidate.count == 4, candidate.hasPrefix("20"), matches.count > 1 {
                    continue
                }
                return candidate
            }
        }
        return nil
    }
}

// MARK: - Native SMS PDU Encoder (UCS-2 / GSM 7-bit + UDH Long SMS)

private enum NativeSMSPDUEncoder {
    struct EncodedPart {
        let tpduLength: Int
        let pduHex: String
    }

    private static var nextConcatRef: UInt8 = UInt8.random(in: 1 ... 254)

    static func encode(recipient: String, text: String) -> [EncodedPart]? {
        guard let daField = encodeDestinationAddress(recipient) else { return nil }

        // Check if pure GSM-7 ASCII (safe fast path for short English / carrier codes like "CXLL" / "10010")
        if let gsm7Septets = encodeGSM7IfPossible(text), gsm7Septets.count <= 160 {
            let packed = packGSM7(gsm7Septets)
            var tpdu: [UInt8] = [0x11, 0x00] // SMS-SUBMIT, VPF relative, MR=0
            tpdu.append(contentsOf: daField)
            tpdu.append(0x00) // PID
            tpdu.append(0x00) // DCS: GSM 7-bit
            tpdu.append(0xAA) // VP: 4 days
            tpdu.append(UInt8(gsm7Septets.count))
            tpdu.append(contentsOf: packed)
            return [EncodedPart(tpduLength: tpdu.count, pduHex: "00" + bytesToHex(tpdu))]
        }

        // UCS-2 (UTF-16BE) — handles Chinese, symbols, emojis, and long messages cleanly
        let utf16Units = Array(text.utf16)
        if utf16Units.count <= 70 {
            let udBytes = utf16ToBigEndianBytes(utf16Units)
            var tpdu: [UInt8] = [0x11, 0x00]
            tpdu.append(contentsOf: daField)
            tpdu.append(0x00) // PID
            tpdu.append(0x08) // DCS: UCS-2
            tpdu.append(0xAA) // VP
            tpdu.append(UInt8(udBytes.count))
            tpdu.append(contentsOf: udBytes)
            return [EncodedPart(tpduLength: tpdu.count, pduHex: "00" + bytesToHex(tpdu))]
        }

        // Split long UCS-2 into 67-unit chunks with 6-byte UDH (never split a UTF-16 surrogate pair)
        var chunks: [[UInt16]] = []
        var offset = 0
        while offset < utf16Units.count {
            var end = min(offset + 67, utf16Units.count)
            if end < utf16Units.count && (0xD800 ... 0xDBFF).contains(utf16Units[end - 1]) {
                end -= 1
            }
            if end <= offset { end = min(offset + 67, utf16Units.count) }
            chunks.append(Array(utf16Units[offset ..< end]))
            offset = end
        }
        guard chunks.count <= 255 else { return nil }

        nextConcatRef = nextConcatRef &+ 1
        if nextConcatRef == 0 { nextConcatRef = 1 }
        let ref = nextConcatRef
        let total = UInt8(chunks.count)

        var parts: [EncodedPart] = []
        for (idx, chunk) in chunks.enumerated() {
            let udh: [UInt8] = [0x05, 0x00, 0x03, ref, total, UInt8(idx + 1)]
            let body = utf16ToBigEndianBytes(chunk)
            var tpdu: [UInt8] = [0x51, 0x00] // SMS-SUBMIT + TP-UDHI (0x40) + VPF relative (0x10)
            tpdu.append(contentsOf: daField)
            tpdu.append(0x00) // PID
            tpdu.append(0x08) // DCS: UCS-2
            tpdu.append(0xAA) // VP
            tpdu.append(UInt8(udh.count + body.count))
            tpdu.append(contentsOf: udh)
            tpdu.append(contentsOf: body)
            parts.append(EncodedPart(tpduLength: tpdu.count, pduHex: "00" + bytesToHex(tpdu)))
        }
        return parts
    }

    private static func encodeDestinationAddress(_ raw: String) -> [UInt8]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let isInternational = trimmed.hasPrefix("+")
        let digits = trimmed.filter { $0 >= "0" && $0 <= "9" }
        guard !digits.isEmpty, digits.count <= 20 else { return nil }

        var bytes: [UInt8] = [UInt8(digits.count), isInternational ? 0x91 : 0x81]
        let chars = Array(digits)
        var i = 0
        while i < chars.count {
            let d1 = UInt8(chars[i].asciiValue! - 48)
            let d2: UInt8 = (i + 1 < chars.count) ? UInt8(chars[i + 1].asciiValue! - 48) : 0x0F
            bytes.append((d2 << 4) | d1)
            i += 2
        }
        return bytes
    }

    private static func encodeGSM7IfPossible(_ text: String) -> [UInt8]? {
        let table: [Character] = Array(
            "@£$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞ\u{001B}ÆæßÉ !\"#¤%&'()*+,-./0123456789:;<=>?¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà"
        )
        var map: [Character: UInt8] = [:]
        for (idx, ch) in table.enumerated() where idx != 0x1B {
            map[ch] = UInt8(idx)
        }
        var septets: [UInt8] = []
        for ch in text {
            guard let code = map[ch] else { return nil }
            septets.append(code)
        }
        return septets
    }

    private static func packGSM7(_ septets: [UInt8]) -> [UInt8] {
        guard !septets.isEmpty else { return [] }
        let outLen = (septets.count * 7 + 7) / 8
        var out = [UInt8](repeating: 0, count: outLen)
        for (i, s) in septets.enumerated() {
            let bitOffset = i * 7
            let byteIndex = bitOffset / 8
            let bitShift = bitOffset % 8
            out[byteIndex] |= (s & 0x7F) << bitShift
            if bitShift > 1 && byteIndex + 1 < outLen {
                out[byteIndex + 1] |= (s & 0x7F) >> (8 - bitShift)
            }
        }
        return out
    }

    private static func utf16ToBigEndianBytes(_ units: [UInt16]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(units.count * 2)
        for u in units {
            bytes.append(UInt8((u >> 8) & 0xFF))
            bytes.append(UInt8(u & 0xFF))
        }
        return bytes
    }

    private static func bytesToHex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined()
    }
}
