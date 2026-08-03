import Foundation

final class DJOneHubManager {
    private var managedProcess: Process?
    private var logHandle: FileHandle?
    private var wakeWorkItem: DispatchWorkItem?
    private var shouldRestartAfterWake = false

    func startIfNeeded() {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:7575/")!)
        request.timeoutInterval = 1
        URLSession.shared.dataTask(with: request) { [weak self] _, response, _ in
            guard (response as? HTTPURLResponse)?.statusCode == nil else { return }
            DispatchQueue.main.async { [weak self] in self?.launchBundledService() }
        }.resume()
    }

    private func launchBundledService() {
        guard managedProcess == nil,
              let resources = Bundle.main.resourceURL else { return }

        let root = resources.appendingPathComponent("DJOneHub", isDirectory: true)
        let executable = root.appendingPathComponent("bin/djonehub-macos")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return }

        let logDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/NetXD", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: logDirectory,
            withIntermediateDirectories: true
        )
        let logURL = logDirectory.appendingPathComponent("djonehub.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }

        guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
        _ = try? handle.seekToEnd()

        let process = Process()
        process.executableURL = executable
        process.arguments = ["-listen", "127.0.0.1:7575"]
        process.currentDirectoryURL = root
        process.standardOutput = handle
        process.standardError = handle
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                self?.logHandle?.closeFile()
                self?.logHandle = nil
                self?.managedProcess = nil
            }
        }

        do {
            try process.run()
            logHandle = handle
            managedProcess = process
        } catch {
            handle.closeFile()
        }
    }

    func prepareForSleep() {
        wakeWorkItem?.cancel()
        wakeWorkItem = nil
        shouldRestartAfterWake = managedProcess?.isRunning == true

        // Release libusb before macOS powers down the USB bus. Keeping the old
        // handle across sleep can leave it permanently stuck at NO_DEVICE.
        if shouldRestartAfterWake {
            stopIfManaged()
        }
    }

    func recoverAfterWake(completion: @escaping () -> Void) {
        wakeWorkItem?.cancel()
        let restartManagedService = shouldRestartAfterWake
        shouldRestartAfterWake = false

        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if restartManagedService {
                self.launchBundledService()
            } else {
                // An externally started service may still be available. Probe it
                // first and only launch the bundled copy when the port is free.
                self.startIfNeeded()
            }
            completion()
        }
        wakeWorkItem = item

        // Start promptly after wake. Network recovery waits separately for USB,
        // DHCP and the default route instead of relying on a fixed delay here.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
    }

    func stopIfManaged() {
        guard let process = managedProcess else { return }
        process.terminationHandler = nil
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()
        logHandle?.closeFile()
        logHandle = nil
        managedProcess = nil
    }

    deinit {
        wakeWorkItem?.cancel()
        stopIfManaged()
    }
}
