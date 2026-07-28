import Foundation

final class DJOneHubManager {
    private var managedProcess: Process?
    private var logHandle: FileHandle?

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
        stopIfManaged()
    }
}
