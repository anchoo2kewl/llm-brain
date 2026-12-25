import AppKit
import CryptoKit
import Foundation

let files = FileManager.default
let isolated = CommandLine.arguments == [CommandLine.arguments[0], "--test-install"]
let home = isolated ? files.temporaryDirectory.appendingPathComponent("BrainHubTest-\(getuid())") : files.homeDirectoryForCurrentUser
let label = "com.llm-brain.hub" + (isolated ? ".test" : "")
let domain = "gui/\(getuid())"
let job = domain + "/" + label
let port = isolated ? "19787" : "8787"
let base = "http://127.0.0.1:" + port
let plist = home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
let state = home.appendingPathComponent(".local/state/llm-brain")
let binary = home.appendingPathComponent("projects/llm-brain/bin/hub")

struct Failure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

func run(_ executable: String, _ args: [String]) throws -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: executable)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    if args.first == "print" { p.standardError = FileHandle.nullDevice }
    try p.run()
    p.waitUntilExit()
    return p.terminationStatus == 0
}

func loaded() throws -> Bool { try run("/bin/launchctl", ["print", job]) }

func stop() throws {
    guard try loaded() else { return }
    guard try run("/bin/launchctl", ["bootout", job]) else { throw Failure("Cannot stop the Hub service.") }
    for _ in 0..<100 {
        if try !loaded() { return }
        Thread.sleep(forTimeInterval: 0.1)
    }
    throw Failure("The previous service has not stopped.")
}

func start() throws {
    guard try run("/bin/launchctl", ["bootstrap", domain, plist.path]) else {
        throw Failure("Cannot start the Hub service.")
    }
}

func get(_ route: String) -> [String: Any]? {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
    task.arguments = ["-q", "--noproxy", "*", "-fs", "--max-time", "1", base + "/api/" + route]
    let pipe = Pipe()
    task.standardOutput = pipe
    do {
        try task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    } catch { return nil }
}

func install() throws {
    guard getuid() != 0 else { throw Failure("Run as the signed-in user without sudo.") }
    let source = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/hub")
    let info = Bundle.main.infoDictionary
    guard let version = info?["HubVersion"] as? String else { throw Failure("Missing Hub version.") }
    let digest = SHA256.hash(data: try Data(contentsOf: source)).map { String(format: "%02x", $0) }.joined()
    guard digest == info?["HubSHA256"] as? String else {
        throw Failure("The bundled server failed verification.")
    }
    for dir in [state, binary.deletingLastPathComponent(), plist.deletingLastPathComponent()] {
        try files.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    let lock = open(state.appendingPathComponent("install.lock").path, O_CREAT | O_RDWR, 0o600)
    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Cannot lock the Hub installation.") }
    defer { close(lock) }
    let existing = files.fileExists(atPath: plist.path)
    let running = try loaded()
    if existing {
        let value = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        guard value?["Label"] as? String == label, let args = value?["ProgramArguments"] as? [String],
              args.starts(with: [binary.path, "serve", "--port", port]), value?["Program"] == nil,
              files.isExecutableFile(atPath: binary.path) else { throw Failure("Custom Hub configuration. No changes made.") }
    } else if running || files.fileExists(atPath: binary.path) {
        throw Failure("An unmanaged Hub already exists. No changes made.")
    }
    if running {
        guard let health = get("hub-update/health") else { throw Failure("Cannot verify the current Hub. Check its status.") }
        if let current = health["version"] as? String, get("cluster/nodes")?["self"] != nil {
            guard current.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else {
                throw Failure("Custom Hub version. No changes made.")
            }
            if current.compare(version, options: .numeric) != .orderedAscending { return }
        }
        guard health["ready"] as? Bool == true else { throw Failure("Hub is busy. Try again when work finishes.") }
    } else if existing {
        throw Failure("Start the existing Hub service before you upgrade it.")
    } else if try run("/usr/bin/nc", ["-z", "127.0.0.1", port]) {
        throw Failure("Another service uses port \(port).")
    }
    let staged = binary.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    try files.copyItem(at: source, to: staged)
    defer { try? files.removeItem(at: staged) }
    let backup = binary.appendingPathExtension("backup-" + UUID().uuidString)
    if existing { try files.copyItem(at: binary, to: backup) }
    var createdConfig = false
    var installed = false
    var started = false
    do {
        if running { try stop() }
        if !existing {
            var args = [binary.path, "serve", "--port", port]
            if isolated {
                args += ["--listen", "127.0.0.1", "--no-scan", "--agent=false", "--taskai", "", "--gateway", "", "--chat-interval", "0"]
            }
            let config: [String: Any] = ["Label": label, "ProgramArguments": args, "KeepAlive": true,
                "RunAtLoad": true, "EnvironmentVariables": ["HOME": home.path, "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]]
            try PropertyListSerialization.data(fromPropertyList: config, format: .xml, options: 0)
                .write(to: plist, options: .withoutOverwriting)
            createdConfig = true
        }
        guard rename(staged.path, binary.path) == 0 else { throw Failure("Cannot install Hub.") }
        installed = true
        try start()
        started = true
        for _ in 0..<60 {
            if get("hub-update/health")?["version"] as? String == version, get("cluster/nodes")?["self"] != nil { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw Failure("Hub did not pass the startup check.")
    } catch {
        if started {
            do { try stop() }
            catch { throw Failure("Cannot stop the failed service. Check its status. Previous executable, if any: \(backup.path)") }
        }
        if existing {
            guard !installed || rename(backup.path, binary.path) == 0 else { throw Failure("Restore the previous Hub from \(backup.path).") }
            if !installed { try? files.removeItem(at: backup) }
            if try !loaded() { try start() }
        } else {
            if installed { try files.removeItem(at: binary) }
            if createdConfig { try files.removeItem(at: plist) }
        }
        throw error
    }
}

func alert(_ title: String, _ detail: String, confirm: Bool = false) -> Bool {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    app.activate(ignoringOtherApps: true)
    let dialog = NSAlert()
    dialog.messageText = title
    dialog.informativeText = detail
    dialog.addButton(withTitle: confirm ? "Install" : "OK")
    if confirm { dialog.addButton(withTitle: "Cancel") }
    return dialog.runModal() == .alertFirstButtonReturn
}

let interactive = CommandLine.arguments.count == 1
if interactive {
    guard alert("Install Brain Hub Server?", "Hub starts at login. It indexes local sessions. Devices that can reach this Mac over Tailscale can read sessions and run commands. Restrict access to trusted devices first.", confirm: true) else { exit(0) }
} else if !isolated && Array(CommandLine.arguments.dropFirst()) != ["--install"] {
    exit(64)
}
do {
    try install()
    print("Hub is ready at " + base)
    if interactive { _ = alert("Hub is ready", "Open Brain Hub and add " + base) }
} catch {
    if interactive { _ = alert("Install failed", error.localizedDescription) }
    else { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)) }
    exit(1)
}
