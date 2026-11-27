// Brightness Overlay for macOS  (EXPERIMENTAL: written without access to a Mac; see docs/macos.md)
//
// Software screen brightness for displays whose brightness cannot be controlled
// (for example some external monitors, or unsupported hardware). It draws a black,
// click-through window over every screen and changes its opacity. It does NOT change
// the real backlight.
//
// Build:   swiftc -O -swift-version 5 brightness-overlay.swift -o brightness-overlay
// Usage:   brightness-overlay start [LEVEL] | set LEVEL | up [N] | down [N] | stop | status | test
// Hotkeys: Control+Option+Up / Control+Option+Down (10% steps) while the overlay is running.

import Cocoa
import Carbon.HIToolbox

let appVersion = "1.0.0"
let programName = "brightness-overlay"
let minLevel = 10
let maxLevel = 100
let defaultStep = 10

func clampLevel(_ level: Int) -> Int { return max(minLevel, min(maxLevel, level)) }

func logLine(_ kind: String, _ message: String) {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss"
    print("\(f.string(from: Date())) \(kind) \(message)")
    fflush(stdout)
}

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(("error: " + message + "\n").data(using: .utf8)!)
    exit(code)
}

// MARK: - State directory (level, pid file, log)

struct State {
    let dir: String
    var levelFile: String { return dir + "/level" }
    var pidFile: String { return dir + "/overlay.pid" }
    var logFile: String { return dir + "/overlay.log" }

    init(override: String?) {
        let env = ProcessInfo.processInfo.environment["BRIGHTNESS_OVERLAY_HOME"]
        let base = override ?? env ?? (NSHomeDirectory() + "/Library/Application Support/BrightnessOverlay")
        dir = URL(fileURLWithPath: base).standardizedFileURL.path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: nil)
    }

    func readLevel() -> Int {
        guard let text = try? String(contentsOfFile: levelFile, encoding: .utf8),
              let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return maxLevel }
        return clampLevel(value)
    }

    func writeLevel(_ level: Int) {
        try? String(clampLevel(level)).write(toFile: levelFile, atomically: true, encoding: .utf8)
    }

    func removePidFile() { try? FileManager.default.removeItem(atPath: pidFile) }
}

func runTool(_ path: String, _ arguments: [String]) -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}

/// Process start time as text (identifies a process even if its PID is reused).
func startStamp(of pid: Int32) -> String {
    return runTool("/bin/ps", ["-o", "lstart=", "-p", String(pid)]).trimmingCharacters(in: .whitespacesAndNewlines)
}

func writePidFile(_ state: State) {
    let content = "\(getpid())\n\(startStamp(of: getpid()))\n"
    try? content.write(toFile: state.pidFile, atomically: true, encoding: .utf8)
}

func pidFileProcess(_ state: State) -> Int32? {
    guard let text = try? String(contentsOfFile: state.pidFile, encoding: .utf8) else { return nil }
    let lines = text.components(separatedBy: "\n")
    guard lines.count >= 2, let pid = Int32(lines[0]) else { return nil }
    let stamp = startStamp(of: pid)
    return (!stamp.isEmpty && stamp == lines[1]) ? pid : nil
}

/// Every overlay daemon using this state directory: the pid-file one plus any orphan.
func findDaemons(_ state: State) -> [Int32] {
    var found = Set<Int32>()
    if let pid = pidFileProcess(state) { found.insert(pid) }
    let listing = runTool("/bin/ps", ["-axo", "pid=,command="])
    for line in listing.components(separatedBy: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[trimmed.startIndex..<space]) else { continue }
        if pid == getpid() { continue }
        let command = String(trimmed[space...])
        if command.contains(" daemon ") && command.contains("--state-dir " + state.dir) { found.insert(pid) }
    }
    return found.sorted()
}

// MARK: - The overlay (runs inside the daemon)

final class OverlayController {
    let state: State
    var level: Int
    var windows: [NSWindow] = []

    init(state: State) {
        self.state = state
        self.level = state.readLevel()
    }

    var alpha: CGFloat { return CGFloat(maxLevel - level) / 100.0 }

    /// One borderless, click-through, always-on-top black window per screen.
    func rebuild() {
        for w in windows { w.orderOut(nil) }
        windows.removeAll()
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.setFrame(screen.frame, display: true)
            w.isOpaque = false
            w.hasShadow = false
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            windows.append(w)
        }
        apply()
    }

    func apply() {
        for w in windows {
            w.backgroundColor = NSColor.black.withAlphaComponent(alpha)
            if level >= maxLevel { w.orderOut(nil) } else { w.orderFrontRegardless() }
        }
    }

    func reload() {
        level = state.readLevel()
        apply()
        logLine("INFO", "level=\(level)")
    }

    func adjust(by delta: Int) {
        level = clampLevel(level + delta)
        state.writeLevel(level)
        apply()
    }
}

var controller: OverlayController?
var signalSources: [DispatchSourceSignal] = []   // kept alive for the life of the daemon
var hotKeyRefs: [EventHotKeyRef?] = []

func installHotKeys() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let handler: EventHandlerUPP = { _, event, _ -> OSStatus in
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
        if status == noErr {
            let delta = hotKeyID.id == 1 ? defaultStep : -defaultStep
            DispatchQueue.main.async { controller?.adjust(by: delta) }
        }
        return noErr
    }
    InstallEventHandler(GetApplicationEventTarget(), handler, 1, &spec, nil, nil)

    let keys: [(UInt32, Int, String)] = [(1, kVK_UpArrow, "Control+Option+Up"), (2, kVK_DownArrow, "Control+Option+Down")]
    for (id, keyCode, name) in keys {
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(keyCode), UInt32(controlKey | optionKey),
                                         EventHotKeyID(signature: OSType(0x42524F56), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        if status == noErr { hotKeyRefs.append(ref) } else { logLine("WARN", "hotkey \(name) could not be registered (in use by another app?)") }
    }
}

func runDaemon(_ state: State) -> Never {
    logLine("INFO", "starting, pid=\(getpid())")
    _ = NSApplication.shared
    _ = NSApp.setActivationPolicy(.accessory)   // no Dock icon, no menu bar

    let c = OverlayController(state: state)
    controller = c
    c.rebuild()
    writePidFile(state)
    installHotKeys()

    NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                           object: nil, queue: .main) { _ in c.rebuild(); logLine("INFO", "screens changed") }

    signal(SIGHUP, SIG_IGN)
    let hup = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
    hup.setEventHandler { c.reload() }
    hup.resume()
    signal(SIGTERM, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    term.setEventHandler { state.removePidFile(); exit(0) }
    term.resume()
    signalSources = [hup, term]

    logLine("READY", "level=\(c.level) screens=\(NSScreen.screens.count)")
    NSApp.run()
    exit(0)
}

// MARK: - Commands (run in the user's terminal)

func sleepSeconds(_ s: Double) { Thread.sleep(forTimeInterval: s) }

func isAlive(_ pid: Int32) -> Bool { return kill(pid, 0) == 0 }

@discardableResult
func stopDaemons(_ state: State) -> Int {
    let pids = findDaemons(state)
    for pid in pids { kill(pid, SIGTERM) }
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline && pids.contains(where: isAlive) { sleepSeconds(0.05) }
    for pid in pids where isAlive(pid) { kill(pid, SIGKILL) }
    state.removePidFile()
    return pids.count
}

func startDaemon(_ state: State) -> Int32 {
    guard let exe = Bundle.main.executableURL else { fail("cannot locate this program's executable") }
    FileManager.default.createFile(atPath: state.logFile, contents: nil)   // truncate: no stale READY line
    guard let log = FileHandle(forWritingAtPath: state.logFile) else { fail("cannot write \(state.logFile)") }
    let child = Process()
    child.executableURL = exe
    child.arguments = ["daemon", "--state-dir", state.dir]
    child.standardOutput = log
    child.standardError = log
    child.standardInput = FileHandle.nullDevice
    do { try child.run() } catch { fail("could not start the overlay: \(error)") }

    var outcome = "timeout"
    var text = ""
    let deadline = Date().addingTimeInterval(15)
    while Date() < deadline {
        sleepSeconds(0.1)
        text = (try? String(contentsOfFile: state.logFile, encoding: .utf8)) ?? ""
        if text.contains(" READY ") { outcome = "ready"; break }
        if text.contains(" ERROR ") { outcome = "error"; break }
        if !child.isRunning { outcome = "exited"; break }
    }
    for line in text.components(separatedBy: "\n") where line.contains(" WARN ") || line.contains(" ERROR ") {
        FileHandle.standardError.write((line + "\n").data(using: .utf8)!)
    }
    if outcome != "ready" { fail("the overlay did not start (\(outcome)). See the log: \(state.logFile)") }
    print("Brightness \(state.readLevel())%  (overlay running, PID \(child.processIdentifier))")
    return child.processIdentifier
}

func ensureRunning(_ state: State) {
    let pids = findDaemons(state)
    if pids.isEmpty { _ = startDaemon(state); return }
    for pid in pids { kill(pid, SIGHUP) }
    print("Brightness \(state.readLevel())%")
}

// MARK: - Argument parsing and dispatch

func usage() -> Never {
    print("""
    Brightness Overlay \(appVersion) - software screen brightness (does not change the real backlight)

    Usage: \(programName) COMMAND
      start [LEVEL]   start (or restart) the overlay at LEVEL (10-100) or the last saved level
      set LEVEL       set brightness, 10-100
      up [N]          brighter by N percent (default \(defaultStep))
      down [N]        dimmer by N percent (default \(defaultStep))
      stop            remove the overlay
      status          show whether it is running (exit code 1 if not)
      test            dim to 50% for 5 seconds, then put everything back

    Hotkeys while running: Control+Option+Up / Control+Option+Down
    """)
    exit(2)
}

func parseNumber(_ text: String?, name: String, range: ClosedRange<Int>) -> Int? {
    guard let text = text else { return nil }
    guard let value = Int(text), range.contains(value) else { fail("\(name) must be a number from \(range.lowerBound) to \(range.upperBound)", code: 2) }
    return value
}

var rawArgs = Array(CommandLine.arguments.dropFirst())
var stateOverride: String?
if let i = rawArgs.firstIndex(of: "--state-dir"), i + 1 < rawArgs.count {
    stateOverride = rawArgs[i + 1]
    rawArgs.removeSubrange(i...(i + 1))
}
guard let command = rawArgs.first else { usage() }
let operand = rawArgs.count > 1 ? rawArgs[1] : nil
let state = State(override: stateOverride)

switch command {
case "daemon":
    runDaemon(state)
case "start":
    stopDaemons(state)
    if let level = parseNumber(operand, name: "LEVEL", range: minLevel...maxLevel) { state.writeLevel(level) }
    _ = startDaemon(state)
case "set":
    guard let level = parseNumber(operand, name: "LEVEL", range: minLevel...maxLevel) else { usage() }
    state.writeLevel(level)
    ensureRunning(state)
case "up", "down":
    let amount = parseNumber(operand, name: "N", range: 1...90) ?? defaultStep
    state.writeLevel(state.readLevel() + (command == "up" ? amount : -amount))
    ensureRunning(state)
case "stop":
    print(stopDaemons(state) > 0 ? "Overlay stopped." : "No overlay was running.")
case "status":
    let pids = findDaemons(state)
    if pids.isEmpty { print("Not running. Start it with: \(programName) start"); exit(1) }
    print("Running (PID \(pids.map { String($0) }.joined(separator: ", "))) at \(state.readLevel())% brightness.")
    print("Settings folder: \(state.dir)")
case "test":
    let wasRunning = !findDaemons(state).isEmpty
    let previous = state.readLevel()
    print("Dimming to 50% for 5 seconds...")
    state.writeLevel(50)
    ensureRunning(state)
    sleepSeconds(5)
    state.writeLevel(previous)
    if wasRunning { ensureRunning(state) } else { stopDaemons(state) }
    print("Back to \(previous)%\(wasRunning ? "" : " (overlay stopped)").")
case "--version", "version":
    print("\(programName) \(appVersion)")
default:
    usage()
}
