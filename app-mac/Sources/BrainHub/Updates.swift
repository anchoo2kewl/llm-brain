import AppKit
import BrainHubCore
import Foundation

@MainActor
enum Updates {
    static var checking = false
    static var automatic: Bool { UserDefaults.standard.object(forKey: "automaticUpdates") as? Bool ?? true }
    static let running = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    static let restartNote = "Sessions run on the hub and stay open. A restart only reopens the app."
    private static let executable = Bundle.main.executableURL
    private static let launchedFile = executable.flatMap(Versions.fileNumber)
    private static var lastCheck: Date?
    private static var lastRequest: Date?
    private static var lastFailed = false
    private static var timer: Timer?

    /// Check now, then every hour. The app also calls `check` after a wake from sleep.
    static func schedule() {
        _ = launchedFile
        NotificationCenter.default.addObserver(forName: HubClient.updateRequested, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let now = Date()
                if let lastRequest, now.timeIntervalSince(lastRequest) < 60 { return }
                lastRequest = now
                check(manual: false)
            }
        }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in MainActor.assumeIsolated { Updates.tick() } }
    }

    private static func tick() {
        if UpdateSchedule.isDue(now: Date(), lastCheck: lastCheck, failed: lastFailed) { check(manual: false) }
    }

    /// Run the update helper. It installs when the user asked or automatic updates are on; otherwise it only
    /// checks, and the toolbar shows "Update Available". A check that is still running makes this do nothing.
    static func check(manual: Bool) {
        guard !checking, let running,
              let helper = Bundle.main.url(forAuxiliaryExecutable: "brain-update") else { return }
        checking = true
        lastCheck = Date()
        // Compare with a version already installed on disk, so the hourly check does not fetch it again.
        let version = AppModel.shared.restartVersion ?? running
        let path = manual || automatic ? Bundle.main.bundleURL.path : ""
        Task {
            let result = await Task.detached(priority: .utility) {
                let process = Process(), pipe = Pipe()
                process.executableURL = helper
                process.arguments = [version, path]
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    return (process.terminationStatus == 0, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                } catch { return (false, error.localizedDescription) }
            }.value
            checking = false
            lastFailed = !result.0
            AppDiagnostics.record("update_check manual=\(manual) ok=\(result.0) result=\(result.1.prefix(120))")
            refreshRestart()
            if result.0 {
                AppModel.shared.availableVersion = Versions.available(inCheck: result.1)
                tellHub()
            }
            // A background check shows only the toolbar's sign, never a dialog.
            if manual {
                let alert = NSAlert()
                alert.messageText = result.0 ? "Brain Hub Updates" : "Update failed"
                alert.informativeText = result.1
                alert.runModal()
            }
        }
    }

    /// Compare the version on disk with the running one. Bundle.main caches its Info.plist, so read the file.
    static func refreshRestart() {
        let plist = Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist")
        let info = NSDictionary(contentsOf: plist)
        let installed = info?["CFBundleShortVersionString"] as? String
        let next = Versions.restart(running: running, installed: installed,
                                    launchedFile: launchedFile, installedFile: executable.flatMap(Versions.fileNumber))
        let staged = info?["BrainHubBuild"] as? String ?? ""
        HubClient.installedPart = HubClient.installedHeader(next, build: staged)
        if AppModel.shared.restartVersion != next { AppModel.shared.restartVersion = next }
        tellHub()
    }

    /// The newest release this app knows of goes to the hub in each request, so the hub can mark an old app.
    private static func tellHub() {
        let model = AppModel.shared
        if let available = model.availableVersion, let installed = model.restartVersion,
           !Versions.isNewer(available, than: installed) {
            model.availableVersion = nil
        }
        HubClient.knownLatest = model.availableVersion ?? model.restartVersion
    }

    /// Open the new version once this process has ended: the single-instance check sends a second copy away while
    /// this one runs. The path and the process id go to the shell as arguments, never as script text.
    static func restart() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"while kill -0 "$1" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open "$2""#, "sh",
                             String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundleURL.path]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Restart failed"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
