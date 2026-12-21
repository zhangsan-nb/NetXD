import AppKit
import Foundation

enum AppRouteMode: String, Codable, CaseIterable, Equatable {
    case systemDefault
    case cellular
    case wifi

    var label: String {
        switch self {
        case .systemDefault: return "默认"
        case .cellular: return "4G"
        case .wifi: return "Wi-Fi"
        }
    }
}

struct SplitRoutingApp: Identifiable, Equatable {
    let id: String
    let displayName: String
    let appPath: String?
    let processNames: [String]
    var mode: AppRouteMode
    var isCustom: Bool
}

struct SplitRoutingSummary: Equatable {
    let cellularCount: Int
    let wifiCount: Int
    let cellularProcesses: [String]
    let wifiProcesses: [String]

    var totalConfigured: Int { cellularCount + wifiCount }
}

/// Scans all installed macOS applications and persists per-app 3-way routing rules
/// (`默认` / `4G` / `Wi-Fi`) for incremental Clash Verge Merge YAML export.
final class AppSplitRoutingStore {
    private struct PersistedCustomApp: Codable {
        let id: String
        let displayName: String
        let appPath: String?
        let processNames: [String]
    }

    private static let modeByIDKey = "splitRoutingModeByAppID"
    private static let legacyEnabledIDsKey = "splitRoutingEnabledAppIDs"
    private static let customAppsKey = "splitRoutingCustomAppsV2"
    private static let processesCacheByIDKey = "splitRoutingProcessesByAppID"

    // Extra verified macOS networking process names for popular apps whose network traffic
    // originates from WebKit/Chromium/Electron helpers.
    private static let knownExtraProcesses: [String: [String]] = [
        "com.tencent.xinWeChat": ["WeChat"],
        "com.google.Chrome": ["Google Chrome", "Google Chrome Helper"],
        "com.apple.Safari": ["Safari", "com.apple.WebKit.Networking"],
        "com.electron.lark": ["Feishu", "Lark", "Feishu Helper", "Lark Helper"],
        "com.bytedance.feishu": ["Feishu", "Feishu Helper"],
        "ru.keepcoder.Telegram": ["Telegram"],
        "com.tencent.qq": ["QQ"],
        "com.microsoft.edgemac": ["Microsoft Edge", "Microsoft Edge Helper"],
        "company.thebrowser.Browser": ["Arc", "Arc Helper"],
        "org.mozilla.firefox": ["firefox"],
        "com.tinyspeck.slackmacgap": ["Slack", "Slack Helper"],
        "com.hnc.Discord": ["Discord", "Discord Helper"],
        "com.microsoft.VSCode": ["Electron", "Code Helper"],
        "com.todesktop.230313mzl4w4u92": ["Cursor", "Cursor Helper"]
    ]

    private static let excludedBundleIDs: Set<String> = [
        "dev.zeyaosiyu.netxd",
        "io.github.clash-verge-rev.clash-verge-rev",
        "com.crossutility.quantumult-x"
    ]

    private let scanQueue = DispatchQueue(label: "dev.zeyaosiyu.NetXD.app-scanner", qos: .userInitiated)
    private let lock = NSLock()

    private var modeByID: [String: AppRouteMode]
    private var processesByID: [String: [String]]
    private var customApps: [PersistedCustomApp]
    private var cachedInstalledApps: [SplitRoutingApp]?

    init() {
        var modes: [String: AppRouteMode] = [:]
        if let rawMap = UserDefaults.standard.dictionary(forKey: Self.modeByIDKey) as? [String: String] {
            for (k, v) in rawMap {
                if let mode = AppRouteMode(rawValue: v), mode != .systemDefault {
                    modes[k] = mode
                }
            }
        } else if let legacy = UserDefaults.standard.stringArray(forKey: Self.legacyEnabledIDsKey), !legacy.isEmpty {
            // Smoothly migrate previous boolean 4G toggles
            for id in legacy {
                modes[id] = .cellular
            }
        }
        self.modeByID = modes
        self.processesByID = (UserDefaults.standard.dictionary(forKey: Self.processesCacheByIDKey) as? [String: [String]]) ?? [:]

        if let data = UserDefaults.standard.data(forKey: Self.customAppsKey),
           let decoded = try? JSONDecoder().decode([PersistedCustomApp].self, from: data) {
            self.customApps = decoded
        } else {
            self.customApps = []
        }
    }

    /// Lightweight synchronous summary for the menu bar popover (zero disk scan).
    func currentSummary() -> SplitRoutingSummary {
        lock.lock()
        let modes = modeByID
        let cachedProcs = processesByID
        let customs = customApps
        lock.unlock()

        var cellularCount = 0
        var wifiCount = 0
        var cellularProcs: [String] = []
        var wifiProcs: [String] = []
        var seenCell: Set<String> = []
        var seenWiFi: Set<String> = []

        let customLookup = Dictionary(uniqueKeysWithValues: customs.map { ($0.id, $0.processNames) })

        for (id, mode) in modes.sorted(by: { $0.key < $1.key }) {
            let procs = cachedProcs[id] ?? customLookup[id] ?? Self.knownExtraProcesses[id] ?? []
            switch mode {
            case .cellular:
                cellularCount += 1
                for p in procs where !p.isEmpty && seenCell.insert(p).inserted {
                    cellularProcs.append(p)
                }
            case .wifi:
                wifiCount += 1
                for p in procs where !p.isEmpty && seenWiFi.insert(p).inserted {
                    wifiProcs.append(p)
                }
            case .systemDefault:
                break
            }
        }

        return SplitRoutingSummary(
            cellularCount: cellularCount,
            wifiCount: wifiCount,
            cellularProcesses: cellularProcs,
            wifiProcesses: wifiProcs
        )
    }

    /// Asynchronously scans all installed macOS applications in `/Applications`,
    /// `~/Applications`, `/System/Applications` (plus running regular apps and custom additions).
    func scanAllInstalledApps(forceRescan: Bool = false, completion: @escaping ([SplitRoutingApp]) -> Void) {
        if !forceRescan {
            lock.lock()
            let cached = cachedInstalledApps
            let modes = modeByID
            lock.unlock()
            if let cached {
                let updated = Self.applyModesAndSort(cached, modes: modes)
                DispatchQueue.main.async { completion(updated) }
                return
            }
        }

        scanQueue.async { [weak self] in
            guard let self else { return }
            let scanned = self.performFullScan()
            self.lock.lock()
            self.cachedInstalledApps = scanned
            for app in scanned where self.modeByID[app.id] != nil {
                self.processesByID[app.id] = app.processNames
            }
            let modes = self.modeByID
            self.persistLocked()
            self.lock.unlock()

            let sorted = Self.applyModesAndSort(scanned, modes: modes)
            DispatchQueue.main.async {
                completion(sorted)
            }
        }
    }

    func setMode(_ mode: AppRouteMode, for app: SplitRoutingApp) -> ([SplitRoutingApp], SplitRoutingSummary) {
        lock.lock()
        if mode == .systemDefault {
            modeByID.removeValue(forKey: app.id)
        } else {
            modeByID[app.id] = mode
            processesByID[app.id] = app.processNames
        }
        persistLocked()
        let base = cachedInstalledApps ?? []
        let modes = modeByID
        lock.unlock()

        return (Self.applyModesAndSort(base, modes: modes), currentSummary())
    }

    func resetAllModes() -> ([SplitRoutingApp], SplitRoutingSummary) {
        lock.lock()
        modeByID.removeAll()
        persistLocked()
        let base = cachedInstalledApps ?? []
        lock.unlock()

        return (Self.applyModesAndSort(base, modes: [:]), currentSummary())
    }

    func addCustomApp(from appURL: URL, initialMode: AppRouteMode = .cellular) -> (app: SplitRoutingApp, allApps: [SplitRoutingApp], summary: SplitRoutingSummary)? {
        let info = Self.inspectAppBundle(at: appURL)
        guard !info.processNames.isEmpty else { return nil }

        let id = info.bundleID ?? "custom.\(info.processNames[0])"
        let persisted = PersistedCustomApp(
            id: id,
            displayName: info.displayName,
            appPath: appURL.path,
            processNames: info.processNames
        )

        lock.lock()
        customApps.removeAll { $0.id == id }
        customApps.insert(persisted, at: 0)
        modeByID[id] = initialMode
        processesByID[id] = info.processNames
        if var cached = cachedInstalledApps {
            cached.removeAll { $0.id == id }
            cached.insert(
                SplitRoutingApp(
                    id: id,
                    displayName: info.displayName,
                    appPath: appURL.path,
                    processNames: info.processNames,
                    mode: initialMode,
                    isCustom: true
                ),
                at: 0
            )
            cachedInstalledApps = cached
        }
        persistLocked()
        let base = cachedInstalledApps ?? []
        let modes = modeByID
        lock.unlock()

        let added = SplitRoutingApp(
            id: id,
            displayName: info.displayName,
            appPath: appURL.path,
            processNames: info.processNames,
            mode: initialMode,
            isCustom: true
        )
        return (added, Self.applyModesAndSort(base, modes: modes), currentSummary())
    }

    func removeCustomApp(id: String) -> ([SplitRoutingApp], SplitRoutingSummary) {
        lock.lock()
        customApps.removeAll { $0.id == id }
        modeByID.removeValue(forKey: id)
        cachedInstalledApps?.removeAll { $0.id == id }
        persistLocked()
        let base = cachedInstalledApps ?? []
        let modes = modeByID
        lock.unlock()

        return (Self.applyModesAndSort(base, modes: modes), currentSummary())
    }

    // MARK: - Full macOS Application Scanner

    private func performFullScan() -> [SplitRoutingApp] {
        lock.lock()
        let customs = customApps
        let modes = modeByID
        lock.unlock()

        var discovered: [SplitRoutingApp] = []
        var seenIDs: Set<String> = []

        // 1. Custom user-added apps
        for custom in customs {
            guard seenIDs.insert(custom.id).inserted else { continue }
            discovered.append(SplitRoutingApp(
                id: custom.id,
                displayName: custom.displayName,
                appPath: custom.appPath,
                processNames: custom.processNames,
                mode: modes[custom.id] ?? .systemDefault,
                isCustom: true
            ))
        }

        // 2. Scan standard macOS application folders (up to 2 levels deep for Utilities/Setapp folders)
        let fm = FileManager.default
        let searchRoots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        ]

        var appURLs: [URL] = []
        for root in searchRoots {
            Self.collectAppBundles(in: root, depth: 0, maxDepth: 2, into: &appURLs)
        }

        // Also include currently running regular GUI apps that may live outside standard folders
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            if let url = running.bundleURL, url.pathExtension == "app" {
                appURLs.append(url)
            }
        }

        for appURL in appURLs {
            let info = Self.inspectAppBundle(at: appURL)
            guard !info.processNames.isEmpty else { continue }
            let id = info.bundleID ?? "path.\(appURL.path)"
            guard !Self.excludedBundleIDs.contains(id),
                  seenIDs.insert(id).inserted else {
                continue
            }
            discovered.append(SplitRoutingApp(
                id: id,
                displayName: info.displayName,
                appPath: appURL.path,
                processNames: info.processNames,
                mode: modes[id] ?? .systemDefault,
                isCustom: false
            ))
        }

        return discovered
    }

    private static func collectAppBundles(in directory: URL, depth: Int, maxDepth: Int, into output: inout [URL]) {
        guard depth <= maxDepth else { return }
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for url in entries {
            if url.pathExtension == "app" {
                output.append(url)
            } else if depth < maxDepth {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                if values?.isDirectory == true && values?.isPackage != true {
                    collectAppBundles(in: url, depth: depth + 1, maxDepth: maxDepth, into: &output)
                }
            }
        }
    }

    private static func inspectAppBundle(
        at appURL: URL
    ) -> (bundleID: String?, displayName: String, processNames: [String]) {
        let bundle = Bundle(url: appURL)
        let bundleID = bundle?.bundleIdentifier

        let localized = FileManager.default.displayName(atPath: appURL.path)
            .replacingOccurrences(of: ".app", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = (bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        let displayName = localized.isEmpty ? fallbackName : localized

        var names: [String] = []
        var seen: Set<String> = []
        func appendName(_ raw: String?) {
            guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  seen.insert(trimmed).inserted else {
                return
            }
            names.append(trimmed)
        }

        appendName(bundle?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String)
        if let bundleID, let extras = knownExtraProcesses[bundleID] {
            for extra in extras { appendName(extra) }
        }

        // Inspect embedded Chromium/Electron Helper bundles (network I/O often lives in Helper)
        let frameworksDir = appURL.appendingPathComponent("Contents/Frameworks", isDirectory: true)
        if let children = try? FileManager.default.contentsOfDirectory(
            at: frameworksDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for child in children where child.pathExtension == "app" {
                let lower = child.lastPathComponent.lowercased()
                guard lower.contains("helper"),
                      !lower.contains("gpu"),
                      !lower.contains("renderer"),
                      !lower.contains("plugin"),
                      !lower.contains("alerts") else {
                    continue
                }
                if let helperBundle = Bundle(url: child) {
                    appendName(helperBundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String)
                }
            }
        }

        return (bundleID, displayName, names)
    }

    private static func applyModesAndSort(
        _ apps: [SplitRoutingApp],
        modes: [String: AppRouteMode]
    ) -> [SplitRoutingApp] {
        apps.map { app in
            var copy = app
            copy.mode = modes[app.id] ?? .systemDefault
            return copy
        }.sorted { lhs, rhs in
            let lConfigured = lhs.mode != .systemDefault
            let rConfigured = rhs.mode != .systemDefault
            if lConfigured != rConfigured { return lConfigured }
            if lhs.mode != rhs.mode {
                let order: [AppRouteMode: Int] = [.cellular: 0, .wifi: 1, .systemDefault: 2]
                return (order[lhs.mode] ?? 2) < (order[rhs.mode] ?? 2)
            }
            return lhs.displayName.localizedStandardCompare(rhs.displayName) == .orderedAscending
        }
    }

    private func persistLocked() {
        let rawMap = Dictionary(uniqueKeysWithValues: modeByID.map { ($0.key, $0.value.rawValue) })
        UserDefaults.standard.set(rawMap, forKey: Self.modeByIDKey)
        UserDefaults.standard.set(processesByID, forKey: Self.processesCacheByIDKey)
        if let data = try? JSONEncoder().encode(customApps) {
            UserDefaults.standard.set(data, forKey: Self.customAppsKey)
        }
    }
}
