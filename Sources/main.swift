import AppKit

if let status = Tools.run(Array(CommandLine.arguments.dropFirst())) { exit(status) }

/// Takes the lock that only one copy of the app can hold, or returns false when another has it.
/// The system drops it when the process ends, however it ends, so it can't go stale.
/// Asking for the list of running apps instead would let two copies started together both stay, or both quit.
func isOnlyCopy() -> Bool {
    let folder = URL.applicationSupportDirectory.appending(path: "Zenda")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = open(folder.appending(path: "lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    // Without a lock file there is nothing to go by, and a flag too many beats none. The descriptor stays open on purpose.
    return file < 0 || flock(file, LOCK_EX | LOCK_NB) == 0
}
guard isOnlyCopy() else {
    print("Zenda is already running")
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
if CommandLine.arguments.contains("--check-window") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { delegate.checkWindow() }
}
app.run()
