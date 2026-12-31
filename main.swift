import Cocoa
import SwiftUI
import IOKit
import IOKit.ps

// Click the desktop tile or the menu bar cup: on = Mac stays on with the lid shut.
//
// The first click asks for the password once and installs a sudo rule that covers
// exactly two commands: "pmset -a disablesleep 1" and "pmset -a disablesleep 0".
// After that nothing prompts. A small watchdog restores normal sleep if the app
// goes away for good or the battery drops under 20%.

let label = Bundle.main.bundleIdentifier ?? "local.lidopen"
let flag = NSTemporaryDirectory() + label + ".on"
let sudo = "/usr/bin/sudo"
let rulePath = "/private/etc/sudoers.d/lidopen-\(getuid())"

// "Always on desktop": a login agent that starts the tile at login and brings
// it back if anything kills it. Choosing Quit still quits, until next login.
enum AlwaysOn {
    static let plist = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    static var enabled: Bool { FileManager.default.fileExists(atPath: plist.path) }
    static var isAgent: Bool { ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label }

    static func enable() throws {
        let job: [String: Any] = [
            "Label": label, "ProgramArguments": [Bundle.main.executablePath!],
            "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false], "ThrottleInterval": 2,
            "ProcessType": "Interactive", "AssociatedBundleIdentifiers": label]
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: plist)
        if isAgent { return }
        // The agent's copy takes over from this one as it starts.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["bootstrap", "gui/\(getuid())", plist.path]
        try p.run()
    }
    static func disable() { try? FileManager.default.removeItem(at: plist) }
}

func sleepDisabled() -> Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return false }
    defer { IOObjectRelease(root) }
    let v = IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)
    return (v?.takeRetainedValue() as? Bool) ?? false
}

// Same rule as the watchdog: on battery and under the cutoff, lid sleep stays normal.
let cutoff = 20
func batteryLow() -> Bool {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              let now = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
        return d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue && now * 100 / max < cutoff
    }
    return false
}

@discardableResult
func run(_ path: String, _ args: [String]) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

enum Power {
    static func set(_ on: Bool) -> Bool {
        run(sudo, ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"])
    }

    static func admin(_ shell: String, _ prompt: String) -> Bool {
        let esc = shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return run("/usr/bin/osascript", ["-e",
            "do shell script \"\(esc)\" with prompt \"\(prompt)\" with administrator privileges"])
    }

    static func install() -> Bool {
        let rule = "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
        // Checked by visudo before it goes live, so a bad rule can never break sudo.
        return admin("umask 077; /bin/mkdir -p /private/etc/sudoers.d; t=$(/usr/bin/mktemp /private/etc/lidopen.XXXXXX) && echo '\(rule)' > $t && /usr/sbin/visudo -cf $t && /bin/chmod 440 $t && /bin/mv $t \(rulePath)",
                     "One time only: let LidOpen switch lid sleep on and off. It will not ask again.")
    }

    static func uninstall() -> Bool {
        admin("/usr/bin/pmset -a disablesleep 0; /bin/rm -f \(rulePath)", "Remove LidOpen's permission to change lid sleep?")
    }

    static func startWatchdog() {
        let pid = getpid()
        try? "\(pid)".write(toFile: flag, atomically: true, encoding: .utf8)
        let sh = """
        me=\(pid); f='\(flag)'
        mine() { [ "$(/bin/cat "$f" 2>/dev/null)" = "$me" ]; }
        while mine && /bin/kill -0 $me 2>/dev/null; do
          b=$(/usr/bin/pmset -g batt); p=$(echo "$b" | /usr/bin/grep -Eo '[0-9]+%' | /usr/bin/head -1 | /usr/bin/tr -d %)
          case "$b" in *"'Battery Power'"*) if [ "${p:-100}" -lt \(cutoff) ]; then low=1; break; fi;; esac
          /bin/sleep 2
        done
        # Give a relaunched copy time to take over before restoring sleep.
        [ -z "$low" ] && mine && /bin/sleep 12
        if mine; then \(sudo) -n /usr/bin/pmset -a disablesleep 0; /bin/rm -f "$f"; fi
        """
        // Own session, so it outlives this app if the app is killed.
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var args: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sh"), strdup("-c"), strdup(sh), nil]
        var child: pid_t = 0
        posix_spawn(&child, "/bin/sh", nil, &attr, &args, nil)
        args.forEach { free($0) }
        posix_spawnattr_destroy(&attr)
        DispatchQueue.global(qos: .background).async { var st: Int32 = 0; waitpid(child, &st, 0) }
    }
}

enum Phase { case off, low, turningOn, approving, on, turningOff, failed }

class Model: ObservableObject {
    @Published var phase = Phase.off
    @Published var pressed = false
    @Published var hover = false
    var busy: Bool { phase == .turningOn || phase == .approving || phase == .turningOff }
    var lit: Bool { phase == .on || phase == .turningOn }

    static func current() -> Phase { sleepDisabled() ? .on : batteryLow() ? .low : .off }

    func toggle() {
        if busy { return }
        let want = phase != .on
        // The watchdog would undo it within seconds, so say why instead.
        if want && batteryLow() { phase = .low; return }
        phase = want ? .turningOn : .turningOff
        DispatchQueue.global(qos: .userInitiated).async {
            var ok = Power.set(want)
            if !ok {
                DispatchQueue.main.sync { self.phase = .approving }
                ok = Power.install() && Power.set(want)
            }
            if ok {
                if want { Power.startWatchdog() } else { try? FileManager.default.removeItem(atPath: flag) }
                for _ in 0..<40 where sleepDisabled() != want { usleep(25_000) }
            }
            DispatchQueue.main.async {
                if ok { self.phase = Model.current(); return }
                self.phase = .failed
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    if self.phase == .failed { self.phase = Model.current() }
                }
            }
        }
    }

    func sync() {
        if busy || phase == .failed { return }
        let real = Model.current()
        if real != phase { phase = real }
    }
}

struct Tile: View {
    @ObservedObject var m: Model
    var title: String {
        switch m.phase {
        case .off: return "Lid sleep"
        case .low: return "Battery low"
        case .turningOn: return "Turning on"
        case .approving: return "Waiting"
        case .on: return "Staying on"
        case .turningOff: return "Turning off"
        case .failed: return "Not changed"
        }
    }
    var detail: String {
        switch m.phase {
        case .off: return "Sleeps when shut"
        case .low: return "Plug in to turn on"
        case .turningOn, .turningOff: return "One moment"
        case .approving: return "Approve once"
        case .on: return "Safe to shut the lid"
        case .failed: return "Click to try again"
        }
    }
    var body: some View {
        let lit = m.lit
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .center) {
                ZStack {
                    Image(systemName: "moon.zzz.fill").opacity(lit ? 0 : 1).scaleEffect(lit ? 0.6 : 1)
                    Image(systemName: "cup.and.saucer.fill").opacity(lit ? 1 : 0).scaleEffect(lit ? 1 : 0.6)
                }
                .font(.system(size: 24, weight: .medium)).frame(width: 34, height: 30)
                Spacer()
                Capsule().fill(lit ? Color.black.opacity(0.8) : Color.white.opacity(0.2))
                    .frame(width: 44, height: 26)
                    .overlay(alignment: lit ? .trailing : .leading) {
                        Circle().fill(.white).padding(3)
                            .overlay { if m.busy { Spinner() } }
                            .frame(width: 26, height: 26)
                    }
            }
            Spacer()
            Text(title).font(.system(size: 19, weight: .bold, design: .rounded))
            Text(detail).font(.system(size: 12, weight: .medium, design: .rounded)).opacity(0.65)
        }
        .contentTransition(.opacity)
        .foregroundStyle(lit ? Color.black : Color.white)
        .padding(16)
        .frame(width: 160, height: 160)
        .background {
            ZStack {
                shape.fill(LinearGradient(colors: [Color(red: 0.20, green: 0.21, blue: 0.28), Color(red: 0.11, green: 0.12, blue: 0.16)],
                                          startPoint: .top, endPoint: .bottom))
                shape.fill(LinearGradient(colors: [Color(red: 1, green: 0.83, blue: 0.42), Color(red: 1, green: 0.68, blue: 0.22)],
                                          startPoint: .top, endPoint: .bottom)).opacity(lit ? 1 : 0)
                shape.strokeBorder(.white.opacity(m.hover ? 0.35 : 0.14), lineWidth: 1)
            }
        }
        .compositingGroup()
        .shadow(color: .black.opacity(0.28), radius: 9, y: 4)
        .scaleEffect(m.pressed ? 0.95 : 1)
        .padding(20)
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: m.phase)
        .animation(.easeOut(duration: 0.1), value: m.pressed)
        .animation(.easeOut(duration: 0.15), value: m.hover)
    }
}

struct Spinner: View {
    @State private var spin = false
    var body: some View {
        Circle().trim(from: 0, to: 0.7)
            .stroke(Color.black.opacity(0.7), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .padding(7)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .animation(.linear(duration: 0.7).repeatForever(autoreverses: false), value: spin)
            .onAppear { spin = true }
    }
}

// The whole tile is the button; dragging moves it.
class TileView: NSHostingView<Tile> {
    var m: Model { rootView.m }
    var down = NSPoint.zero
    override func hitTest(_ p: NSPoint) -> NSView? { frame.insetBy(dx: 20, dy: 20).contains(p) ? self : nil }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self && $0.userInfo?["tile"] != nil }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds.insetBy(dx: 20, dy: 20), options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: ["tile": true]))
    }
    override func mouseEntered(with e: NSEvent) { m.hover = true }
    override func mouseExited(with e: NSEvent) { m.hover = false }
    override func mouseDown(with e: NSEvent) { down = e.locationInWindow; m.pressed = true }
    override func mouseDragged(with e: NSEvent) {
        let p = e.locationInWindow
        if m.pressed && hypot(p.x - down.x, p.y - down.y) > 4 { m.pressed = false; window?.performDrag(with: e) }
    }
    override func mouseUp(with e: NSEvent) { if m.pressed { m.pressed = false; m.toggle() } }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { rootView.title + ", " + rootView.detail }
    override func accessibilityPerformPress() -> Bool { m.toggle(); return true }
}

class App: NSObject, NSApplicationDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let model = Model()
    var watch: Any?
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)

    func applicationDidFinishLaunching(_ n: Notification) {
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: label)
            .filter { $0.processIdentifier != getpid() }
        if AlwaysOn.isAgent { others.forEach { $0.terminate() } }
        else if !others.isEmpty { exit(0) }

        model.sync()
        // Relaunched while on: take over from the copy that went away.
        if model.phase == .on && FileManager.default.fileExists(atPath: flag) { Power.startWatchdog() }
        showTile()
        item.button?.target = self
        item.button?.action = #selector(click)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        watch = model.$phase.sink { [weak self] p in self?.icon(p) }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in self.model.sync() }
        if !AlwaysOn.enabled && !UserDefaults.standard.bool(forKey: "asked") {
            DispatchQueue.main.async { self.ask() }
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        guard FileManager.default.fileExists(atPath: flag), sleepDisabled() else { return }
        if Power.set(false) { try? FileManager.default.removeItem(atPath: flag) }
    }

    func showTile() {
        panel.contentView = TileView(rootView: Tile(m: model))
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if let s = NSScreen.main?.visibleFrame { panel.setFrameOrigin(NSPoint(x: s.minX + 4, y: s.minY + 4)) }
        // Keep the spot chosen in the first version (same tile, 20pt margin added).
        if let old = UserDefaults.standard.string(forKey: "NSWindow Frame tile")?.split(separator: " "),
           old.count > 1, let x = Double(old[0]), let y = Double(old[1]) {
            panel.setFrameOrigin(NSPoint(x: x - 20, y: y - 20))
        }
        panel.setFrameAutosaveName("tile3")
        panel.orderFrontRegardless()
    }

    func icon(_ p: Phase) {
        let on = p == .on || p == .turningOn
        let img = NSImage(systemSymbolName: on ? "cup.and.saucer.fill" : "cup.and.saucer",
                          accessibilityDescription: on ? "Staying on with lid shut" : "Normal sleep")
        img?.isTemplate = true
        item.button?.image = img
        item.button?.appearsDisabled = p == .turningOn || p == .turningOff || p == .approving
        item.button?.toolTip = on ? "Staying on with the lid shut" : p == .low ? "Battery low. Plug in to turn on" : "Sleeps when shut"
    }

    @objc func click() {
        guard NSApp.currentEvent?.type == .rightMouseUp else { model.toggle(); return }
        let m = NSMenu()
        let always = m.addItem(withTitle: "Always on Desktop", action: #selector(toggleAlways), keyEquivalent: "")
        always.target = self
        always.state = AlwaysOn.enabled ? .on : .off
        if FileManager.default.fileExists(atPath: rulePath) {
            m.addItem(withTitle: "Remove One-Click Permission…", action: #selector(removeRule), keyEquivalent: "").target = self
        }
        m.addItem(.separator())
        m.addItem(withTitle: "Quit LidOpen", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = m
        item.button?.performClick(nil)
        item.menu = nil
    }

    @objc func removeRule() {
        DispatchQueue.global().async {
            if Power.uninstall() { try? FileManager.default.removeItem(atPath: flag) }
        }
    }

    func ask() {
        let a = NSAlert()
        a.messageText = "Keep LidOpen on your desktop all the time?"
        a.informativeText = "It will open when you log in and come back if it gets closed. You can change this by right-clicking the cup in the menu bar."
        a.addButton(withTitle: "Always Keep It There")
        a.addButton(withTitle: "Not Now")
        NSApp.activate(ignoringOtherApps: true)
        let yes = a.runModal() == .alertFirstButtonReturn
        UserDefaults.standard.set(true, forKey: "asked")
        if yes { setAlways(true) }
    }

    func setAlways(_ on: Bool) {
        if !on { AlwaysOn.disable(); return }
        do { try AlwaysOn.enable() } catch { NSAlert(error: error).runModal() }
    }

    @objc func toggleAlways() { setAlways(!AlwaysOn.enabled) }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
