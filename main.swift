import AppKit
import SwiftUI
import IOKit.ps
import EventKit
import ServiceManagement

final class Model: ObservableObject {
    @Published var hover = false
    @Published var message: String? = nil
    func show(_ t: String) {
        message = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if self.message == t { self.message = nil } }
    }
}
let model = Model()
var fingers: [CGPoint] = []        // 0...1, (0,0) sol alt
var edgeStart: CGPoint? = nil
var clickCount = 0
var lastClick = Date.distantPast
var middleDown = false
var swallowUp = false
var tapPort: CFMachPort?

// 0 ses+, 1 ses-, 2 parlaklık+, 3 parlaklık-, 16 oynat, 17 ileri, 18 geri
func mediaKey(_ key: Int) {
    for down in [true, false] {
        NSEvent.otherEvent(with: .systemDefined, location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00),
            timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
            data1: (key << 16) | ((down ? 0xa : 0xb) << 8), data2: -1)?
            .cgEvent?.post(tap: .cghidEventTap)
    }
}

func logo(_ s: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let c = NSGraphicsContext.current?.cgContext else { return false }
        let line = CGMutablePath()
        line.addLines(between: [CGPoint(x: s * 0.2, y: s * 0.78), CGPoint(x: s * 0.5, y: s * 0.22), CGPoint(x: s * 0.8, y: s * 0.78)])
        let v = line.copy(strokingWithWidth: s * 0.24, lineCap: .round, lineJoin: .round, miterLimit: 10)
        c.addPath(v); c.setFillColor(NSColor(white: 1, alpha: 0.6).cgColor); c.fillPath()
        c.addPath(v); c.setStrokeColor(NSColor(white: 1, alpha: 0.95).cgColor); c.setLineWidth(max(s * 0.03, 0.7)); c.strokePath()
        return true
    }
}

var shotPanel: NSPanel?
var shotTimer: Timer?
func showShot(_ img: NSImage) {
    shotPanel?.orderOut(nil)
    let view = VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
            Image(nsImage: logo(22))
            Text("Screenshot").font(.headline)
        }
        Image(nsImage: img).resizable().scaledToFit().frame(width: 240, height: 150)
        Text("Panoya kopyalandı, ⌘V ile yapıştır").font(.caption).foregroundColor(.secondary)
    }
    .padding(14)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    let host = NSHostingView(rootView: view)
    let z = host.fittingSize
    let scr = NSScreen.main ?? NSScreen.screens[0]
    let p = NSPanel(contentRect: CGRect(x: scr.visibleFrame.minX + 12, y: scr.visibleFrame.maxY - z.height - 12,
        width: z.width, height: z.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.level = .statusBar
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    p.contentView = host
    p.orderFrontRegardless()
    shotPanel = p
    shotTimer?.invalidate()
    shotTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { _ in p.orderOut(nil) }
}

func screenshot() {
    if !CGPreflightScreenCaptureAccess() {
        _ = CGRequestScreenCaptureAccess()
        model.show("Ekran Kaydı izni ver, VTools'u yeniden aç")
        return
    }
    shotPanel?.orderOut(nil)
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH.mm.ss"
    let path = NSHomeDirectory() + "/Desktop/Ekran_\(f.string(from: Date())).png"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = [path]
    p.terminationHandler = { _ in
        DispatchQueue.main.async {
            guard let img = NSImage(contentsOfFile: path) else { model.show("Görüntü alınamadı"); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([img])
            showShot(img)
        }
    }
    try? p.run()
}

struct Clip: Identifiable {
    let id = UUID()
    let text: String?
    let image: NSImage?
}
final class History: ObservableObject { @Published var items: [Clip] = [] }
let history = History()
var lastChange = NSPasteboard.general.changeCount

// Panoyu izler; şifre yöneticilerinin gizli işaretlediklerini almaz
func checkPasteboard() {
    let pb = NSPasteboard.general
    guard pb.changeCount != lastChange else { return }
    lastChange = pb.changeCount
    if pb.types?.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) == true { return }
    if let t = pb.string(forType: .string) {
        history.items.removeAll { $0.text == t }
        history.items.insert(Clip(text: t, image: nil), at: 0)
    } else if let i = NSImage(pasteboard: pb) {
        history.items.insert(Clip(text: nil, image: i), at: 0)
    }
    if history.items.count > 30 { history.items.removeLast() }
}

var clipPanel: NSPanel?
func copyClip(_ c: Clip) {
    let pb = NSPasteboard.general
    pb.clearContents()
    if let t = c.text { pb.setString(t, forType: .string) }
    else if let i = c.image { pb.writeObjects([i]) }
    clipPanel?.orderOut(nil); clipPanel = nil
    model.show("Kopyalandı, ⌘V ile yapıştır")
}

struct ClipList: View {
    @ObservedObject var h = history
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(nsImage: logo(22))
                Text("Pano").font(.headline)
                Spacer()
                Button("Temizle") { h.items = [] }
                Button("Kapat") { clipPanel?.orderOut(nil); clipPanel = nil }
            }
            ScrollView {
                VStack(spacing: 6) {
                    ForEach(h.items) { c in
                        Button { copyClip(c) } label: {
                            Group {
                                if let t = c.text { Text(t).lineLimit(3) }
                                else if let i = c.image { Image(nsImage: i).resizable().scaledToFit().frame(height: 80) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 320, height: 420)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

func toggleClips() {
    if let p = clipPanel { p.orderOut(nil); clipPanel = nil; return }
    let scr = NSScreen.main ?? NSScreen.screens[0]
    let p = NSPanel(contentRect: CGRect(x: scr.visibleFrame.minX + 12, y: scr.visibleFrame.maxY - 432,
        width: 320, height: 420), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    p.isOpaque = false
    p.backgroundColor = .clear
    p.level = .statusBar
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    p.contentView = NSHostingView(rootView: ClipList())
    p.orderFrontRegardless()
    clipPanel = p
}

// 4 parmakla iki kez dokunma ya da tıklama
var fourStart: (time: Date, point: CGPoint)? = nil
var fourMoved = false
var lastFourTap = Date.distantPast
func fourFingers(_ pts: [CGPoint]) {
    if pts.count == 4 {
        let c = CGPoint(x: pts.map { $0.x }.reduce(0, +) / 4, y: pts.map { $0.y }.reduce(0, +) / 4)
        if let s = fourStart { if hypot(c.x - s.point.x, c.y - s.point.y) > 0.05 { fourMoved = true } }
        else { fourStart = (Date(), c); fourMoved = false }
    } else if pts.isEmpty, let s = fourStart {
        fourStart = nil
        guard !fourMoved, Date().timeIntervalSince(s.time) < 0.4 else { return }
        if Date().timeIntervalSince(lastFourTap) < 0.7 { lastFourTap = .distantPast; run("four") }
        else { lastFourTap = Date() }
    }
}

final class Prefs: ObservableObject {
    let d = UserDefaults.standard
    @Published var zones: [String: String] { didSet { d.set(zones, forKey: "zones") } }
    @Published var apps: [String: String] { didSet { d.set(apps, forKey: "apps") } }
    @Published var step: Double { didSet { d.set(step, forKey: "step") } }
    @Published var edge: Double { didSet { d.set(edge, forKey: "edge") } }
    @Published var corner: Double { didSet { d.set(corner, forKey: "corner") } }
    @Published var taps: Int { didSet { d.set(taps, forKey: "taps") } }
    @Published var guardMode: Int { didSet { d.set(guardMode, forKey: "guard") } }
    init() {
        zones = d.dictionary(forKey: "zones") as? [String: String] ?? ["bl": "screenshot", "left": "bright", "right": "volume", "three": "middle", "four": "clipboard"]
        apps = d.dictionary(forKey: "apps") as? [String: String] ?? [:]
        step = d.object(forKey: "step") as? Double ?? 0.07
        edge = d.object(forKey: "edge") as? Double ?? 0.06
        corner = d.object(forKey: "corner") as? Double ?? 0.22
        taps = d.object(forKey: "taps") as? Int ?? 3
        guardMode = d.integer(forKey: "guard")
    }
}
let prefs = Prefs()

var awake: Process?
func run(_ zone: String) {
    switch prefs.zones[zone] ?? "none" {
    case "screenshot": screenshot()
    case "clipboard": toggleClips()
    case "playpause": control("playpause", 16)
    case "next": control("next track", 17)
    case "mute": mediaKey(7)
    case "mission": NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
    case "sleep": _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["displaysleepnow"])
    case "awake":
        if let p = awake { p.terminate(); awake = nil; model.show("Uyanık tutma kapalı") }
        else {
            awake = try? Process.run(URL(fileURLWithPath: "/usr/bin/caffeinate"), arguments: ["-di", "-w", "\(getpid())"])
            model.show("Mac uyanık kalacak")
        }
    case "app": if let a = prefs.apps[zone] { NSWorkspace.shared.open(URL(fileURLWithPath: a)) }
    default: break
    }
}

var cornerStart: (time: Date, zone: String, point: CGPoint)? = nil
var lastZone = ""
func cornerTap(_ pts: [CGPoint]) {
    if pts.count == 1 {
        let p = pts[0], c = prefs.corner
        if fingers.isEmpty {
            let x = p.x < c ? "l" : (p.x > 1 - c ? "r" : "")
            let y = p.y < c * 1.4 ? "b" : (p.y > 1 - c * 1.4 ? "t" : "")
            cornerStart = x.isEmpty || y.isEmpty ? nil : (Date(), y + x, p)
        } else if let s = cornerStart, hypot(p.x - s.point.x, p.y - s.point.y) > 0.06 { cornerStart = nil }
    } else if pts.isEmpty, let s = cornerStart {
        cornerStart = nil
        guard Date().timeIntervalSince(s.time) < 0.4 else { return }
        clickCount = s.zone == lastZone && Date().timeIntervalSince(lastClick) < 0.6 ? clickCount + 1 : 1
        lastClick = Date(); lastZone = s.zone
        if clickCount == prefs.taps { clickCount = 0; run(s.zone) }
    } else if pts.count > 1 { cornerStart = nil }
}

// Kenar kaydırma: yanlışlıkla çalışmasın diye önce "kurulması" gerekir
var edgeSince = Date()
var armed = false
var frozen = CGPoint.zero
func edgeSwipe(_ pts: [CGPoint]) {
    guard pts.count == 1, let p = pts.first else { edgeStart = nil; armed = false; return }
    if fingers.isEmpty {
        edgeStart = (p.x < prefs.edge || p.x > 1 - prefs.edge) ? p : nil
        edgeSince = Date(); armed = false
        return
    }
    guard let s = edgeStart else { return }
    let zone = s.x > 0.5 ? "right" : "left"
    let action = prefs.zones[zone] ?? "none"
    if action == "none" { return }
    if !armed {
        switch prefs.guardMode {
        case 0:
            if Date().timeIntervalSince(edgeSince) < 0.3 {
                if hypot(p.x - s.x, p.y - s.y) > 0.03 { edgeStart = nil }
                return
            }
        case 1: if !NSEvent.modifierFlags.contains(.function) { return }
        default: break
        }
        armed = true; edgeStart = p
        frozen = CGEvent(source: nil)?.location ?? .zero
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        return
    }
    CGWarpMouseCursorPosition(frozen)
    guard abs(p.y - s.y) > prefs.step else { return }
    let up = p.y > s.y
    mediaKey(action == "volume" ? (up ? 0 : 1) : (up ? 2 : 3))
    edgeStart = CGPoint(x: s.x, y: p.y)
}

func touched(_ pts: [CGPoint]) {
    cornerTap(pts)
    fourFingers(pts)
    edgeSwipe(pts)
    fingers = pts
}

struct ZonePicker: View {
    @ObservedObject var p = prefs
    let zone: String
    let title: String
    var body: some View {
        let edge = zone == "left" || zone == "right"
        var list = edge ? [("none", "Boş"), ("volume", "Ses"), ("bright", "Parlaklık")]
            : [("none", "Boş"), ("screenshot", "Ekran görüntüsü"), ("clipboard", "Pano"), ("playpause", "Oynat/Durdur"),
               ("next", "Sonraki şarkı"), ("mute", "Sessize al"), ("mission", "Mission Control"), ("sleep", "Ekranı kapat"),
               ("awake", "Uyanık tut"), ("app", "Uygulama aç…")]
        if zone == "three" { list.append(("middle", "Orta tık")) }
        return VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundColor(.secondary)
            Picker("", selection: Binding(get: { p.zones[zone] ?? "none" }, set: { v in
                p.zones[zone] = v
                guard v == "app" else { return }
                let o = NSOpenPanel()
                o.directoryURL = URL(fileURLWithPath: "/Applications")
                if o.runModal() == .OK, let u = o.url { p.apps[zone] = u.path }
            })) { ForEach(list, id: \.0) { Text($0.1).tag($0.0) } }
            .labelsHidden().frame(width: 140)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var p = prefs
    @State var login = SMAppService.mainApp.status == .enabled
    var body: some View {
        TabView {
            VStack(spacing: 14) {
                VStack {
                    HStack { ZonePicker(zone: "tl", title: "Sol üst"); Spacer(); ZonePicker(zone: "tr", title: "Sağ üst") }
                    Spacer()
                    HStack { ZonePicker(zone: "left", title: "Sol kenar"); Spacer(); ZonePicker(zone: "right", title: "Sağ kenar") }
                    Spacer()
                    HStack { ZonePicker(zone: "bl", title: "Sol alt"); Spacer(); ZonePicker(zone: "br", title: "Sağ alt") }
                }
                .padding(14).frame(width: 460, height: 270)
                .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 18))
                HStack(spacing: 30) { ZonePicker(zone: "three", title: "3 parmak tık"); ZonePicker(zone: "four", title: "4 parmak çift dokunuş") }
            }.tabItem { Text("Trackpad") }
            Form {
                Slider(value: $p.step, in: 0.02...0.18) { Text("Ses/parlaklık: hızlı ↔ yavaş") }
                Slider(value: $p.edge, in: 0.03...0.12) { Text("Kenar genişliği") }
                Slider(value: $p.corner, in: 0.12...0.32) { Text("Köşe büyüklüğü") }
                Stepper("Köşeye dokunma sayısı: \(p.taps)", value: $p.taps, in: 2...4)
                Picker("Kenar kilidi", selection: $p.guardMode) {
                    Text("Kısa bekle, sonra kaydır").tag(0)
                    Text("Fn basılıyken").tag(1)
                    Text("Kilit yok").tag(2)
                }
                Toggle("Mac açılınca başlat", isOn: Binding(get: { login }, set: { v in
                    if v { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                    login = SMAppService.mainApp.status == .enabled
                }))
            }.padding(20).tabItem { Text("Hassasiyet") }
            VStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 80, height: 80)
                Text("VTools").font(.title.bold())
                Text("Developer: Vefa Çiftçi")
                Link("github.com/QUQAAS", destination: URL(string: "https://github.com/QUQAAS/")!)
                if let r = Bundle.main.object(forInfoDictionaryKey: "RepoURL") as? String, let u = URL(string: r) {
                    Link("GitHub Repository", destination: u)
                }
            }.tabItem { Text("About") }
        }.padding(16).frame(width: 520, height: 430)
    }
}

var settingsWindow: NSWindow?
final class MenuActions: NSObject {
    @objc func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "VTools Ayarlar"
            w.isReleasedWhenClosed = false
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}
let menuActions = MenuActions()

// Apple'ın belgelemediği MultitouchSupport kütüphanesi
typealias Frame = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
typealias CreateList = @convention(c) () -> Unmanaged<CFArray>
typealias Register = @convention(c) (UnsafeMutableRawPointer, Frame) -> Void
typealias Start = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void

let onFrame: Frame = { _, data, n, _, _ in
    var pts: [CGPoint] = []
    if let d = data {
        for i in 0..<Int(n) {
            let t = d + i * 96
            let state = t.load(fromByteOffset: 20, as: Int32.self)
            if state == 3 || state == 4 {
                pts.append(CGPoint(x: CGFloat(t.load(fromByteOffset: 32, as: Float.self)),
                                   y: CGFloat(t.load(fromByteOffset: 36, as: Float.self))))
            }
        }
    }
    DispatchQueue.main.async { touched(pts) }
    return 0
}

var devices: CFArray?
func startTrackpad() {
    guard let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
          let a = dlsym(lib, "MTDeviceCreateList"), let b = dlsym(lib, "MTRegisterContactFrameCallback"),
          let c = dlsym(lib, "MTDeviceStart") else { model.show("Trackpad okunamadı"); return }
    let list = unsafeBitCast(a, to: CreateList.self)().takeRetainedValue()
    devices = list
    for i in 0..<CFArrayGetCount(list) {
        let dev = UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(list, i)!)
        unsafeBitCast(b, to: Register.self)(dev, onFrame)
        unsafeBitCast(c, to: Start.self)(dev, 0)
    }
}

let onClick: CGEventTapCallBack = { _, type, event, _ in
    let pass = Unmanaged.passUnretained(event)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let t = tapPort { CGEvent.tapEnable(tap: t, enable: true) }
        return pass
    }
    if type == .leftMouseDown && fingers.count == 3 {
        let a = prefs.zones["three"] ?? "none"
        if a == "middle" { middleDown = true }
        else if a != "none" { swallowUp = true; DispatchQueue.main.async { run("three") }; return nil }
    }
    if swallowUp && type == .leftMouseUp { swallowUp = false; return nil }
    if middleDown {
        if type == .leftMouseUp { middleDown = false }
        event.type = type == .leftMouseDown ? .otherMouseDown : (type == .leftMouseUp ? .otherMouseUp : .otherMouseDragged)
        event.setIntegerValueField(.mouseEventButtonNumber, value: 2)
    }
    return pass
}

func startClicks() {
    let mask = [CGEventType.leftMouseDown, .leftMouseUp, .leftMouseDragged]
        .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
    tapPort = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
        options: .defaultTap, eventsOfInterest: mask, callback: onClick, userInfo: nil)
    guard let t = tapPort else { model.show("Erişilebilirlik izni ver, yeniden aç"); return }
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
}

final class Live: ObservableObject {
    @Published var title: String? = nil
    @Published var artist = ""
    @Published var player: String? = nil
    @Published var playing = false
    @Published var position = 0.0
    @Published var duration = 1.0
    @Published var events: [String] = []
    @Published var cover: NSImage? = nil
    @Published var timerEnd: Date? = nil
    @Published var battery = 0
    @Published var ram = 0
}
let live = Live()
var trackKey = ""

func script(_ src: String) -> NSAppleEventDescriptor? {
    var err: NSDictionary?
    let r = NSAppleScript(source: src)?.executeAndReturnError(&err)
    return err == nil ? r : nil
}

// Yalnızca Spotify ve Müzik uygulaması okunur
func updateSong() {
    let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
    for (id, name) in [("com.spotify.client", "Spotify"), ("com.apple.Music", "Music")] where running.contains(id) {
        guard let r = script("""
            tell application "\(name)"
                if player state is stopped then return ""
                return (name of current track) & linefeed & (artist of current track) & linefeed & ((player position) as integer) & linefeed & ((duration of current track) as integer) & linefeed & ((player state is playing) as text)
            end tell
            """)?.stringValue, !r.isEmpty else { continue }
        let a = r.components(separatedBy: "\n")
        guard a.count == 5 else { continue }
        live.player = name; live.title = a[0]; live.artist = a[1]
        live.position = Double(a[2]) ?? 0
        live.duration = max((Double(a[3]) ?? 1) / (name == "Spotify" ? 1000 : 1), 1)
        live.playing = a[4] == "true"
        let key = a[0] + a[1]
        guard key != trackKey else { return }
        trackKey = key
        live.cover = nil
        if name == "Music" {
            if let d = script("tell application \"Music\" to get raw data of artwork 1 of current track")?.data {
                live.cover = NSImage(data: d)
            }
        } else if let u = script("tell application \"Spotify\" to get artwork url of current track")?.stringValue,
                  let url = URL(string: u) {
            URLSession.shared.dataTask(with: url) { d, _, _ in
                DispatchQueue.main.async { if trackKey == key, let d = d { live.cover = NSImage(data: d) } }
            }.resume()
        }
        return
    }
    live.title = nil; live.cover = nil; live.player = nil; live.playing = false; trackKey = ""
}

func control(_ cmd: String, _ key: Int? = nil) {
    if let p = live.player { _ = script("tell application \"\(p)\" to \(cmd)"); updateSong() }
    else if let k = key { mediaKey(k) }
}

let store = EKEventStore()
func updateCalendar() {
    let now = Date()
    let end = Calendar.current.startOfDay(for: now).addingTimeInterval(172800)
    let list = store.events(matching: store.predicateForEvents(withStart: now, end: end, calendars: nil))
    live.events = list.sorted { $0.startDate < $1.startDate }.prefix(3).map { e in
        let day = Calendar.current.isDateInToday(e.startDate) ? "Bugün" : "Yarın"
        let time = e.isAllDay ? "tüm gün" : e.startDate.formatted(date: .omitted, time: .shortened)
        return "\(day) \(time)  \(e.title ?? "")"
    }
}

func updateStats() {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    for src in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
        if let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
           let c = d[kIOPSCurrentCapacityKey] as? Int { live.battery = c }
    }
    var vm = vm_statistics64()
    var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
    let ok = withUnsafeMutablePointer(to: &vm) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
        }
    }
    if ok == KERN_SUCCESS {
        let pages = UInt64(vm.active_count) + UInt64(vm.wire_count) + UInt64(vm.compressor_page_count)
        live.ram = Int(pages * UInt64(getpagesize()) * 100 / ProcessInfo.processInfo.physicalMemory)
    }
    if let e = live.timerEnd, e <= Date() {
        live.timerEnd = nil
        NSSound(named: "Glass")?.play()
        model.show("Süre doldu")
    }
}

// Çubukların rengi kapağın ortalama renginden gelir
func coverColor(_ img: NSImage?) -> Color {
    guard let data = img?.tiffRepresentation, let src = NSBitmapImageRep(data: data),
          let one = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
              bytesPerRow: 0, bitsPerPixel: 0) else { return .gray }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: one)
    src.draw(in: NSRect(x: 0, y: 0, width: 1, height: 1))
    NSGraphicsContext.restoreGraphicsState()
    guard let c = one.colorAt(x: 0, y: 0) else { return .gray }
    return Color(hue: Double(c.hueComponent), saturation: Double(c.saturationComponent),
                 brightness: max(Double(c.brightnessComponent), 0.6))
}

struct Wave: View {
    let color: Color
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.08)) { c in
            let t = c.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<6, id: \.self) { i in
                    Capsule().fill(color)
                        .frame(width: 2.5, height: 5 + 13 * abs(sin(t * (3 + Double(i % 3)) + Double(i) * 1.3)))
                }
            }
        }
    }
}

struct Island: View {
    @ObservedObject var m = model
    @ObservedObject var l = live
    let notchW: CGFloat
    let notchH: CGFloat
    var cover: some View {
        Group {
            if let c = l.cover { Image(nsImage: c).resizable() }
            else { Image(systemName: "music.note") }
        }
    }
    func left(_ e: Date) -> some View {
        Text(timerInterval: Date()...max(e, Date()), countsDown: true).monospacedDigit()
    }
    var body: some View {
        let open = m.hover || m.message != nil
        let active = l.playing || l.timerEnd != nil
        VStack(spacing: 10) {
            HStack {
                if !open && active {
                    if l.playing { cover.frame(width: 22, height: 22).cornerRadius(5) }
                    Spacer()
                    if let e = l.timerEnd { left(e).font(.system(size: 11)).frame(width: 40) }
                    else { Wave(color: coverColor(l.cover)) }
                }
            }
            .padding(.horizontal, 6)
            .frame(height: notchH)
            if let msg = m.message {
                Text(msg).font(.system(size: 13, weight: .medium))
            } else if m.hover {
                if let t = l.title {
                    HStack(spacing: 10) {
                        cover.frame(width: 44, height: 44).cornerRadius(8)
                        VStack(alignment: .leading) {
                            Text(t).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Text(l.artist).font(.caption).foregroundColor(.gray).lineLimit(1)
                        }
                        Spacer()
                    }.padding(.horizontal, 20)
                }
                if l.title != nil {
                    Slider(value: $l.position, in: 0...l.duration) { editing in
                        if !editing { control("set player position to \(Int(l.position))") }
                    }.padding(.horizontal, 20)
                }
                HStack(spacing: 28) {
                    Button { control("previous track", 18) } label: { Image(systemName: "backward.fill") }
                    Button { control("playpause", 16) } label: { Image(systemName: l.playing ? "pause.fill" : "play.fill") }
                    Button { control("next track", 17) } label: { Image(systemName: "forward.fill") }
                }.font(.title3).buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 3) {
                    if l.events.isEmpty { Text("Yaklaşan etkinlik yok").foregroundColor(.gray) }
                    ForEach(l.events, id: \.self) { Text($0).lineLimit(1) }
                }.font(.caption).padding(.horizontal, 20)
                HStack(spacing: 14) {
                    Image(systemName: "timer")
                    if let e = l.timerEnd {
                        left(e)
                        Button("İptal") { l.timerEnd = nil }
                    } else {
                        ForEach([1, 5, 25], id: \.self) { n in
                            Button("\(n) dk") { l.timerEnd = Date().addingTimeInterval(Double(n * 60)) }
                        }
                    }
                }.buttonStyle(.plain)
                Text("Pil %\(l.battery)   RAM %\(l.ram)").font(.caption).foregroundColor(.gray)
            }
        }
        .foregroundColor(.white)
        .padding(.bottom, open ? 12 : 0)
        .frame(width: open ? 360 : (active ? notchW + (l.timerEnd != nil ? 96 : 66) : notchW))
        .background(Color.black)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 18, bottomTrailingRadius: 18))
        .onHover { m.hover = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: open)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens[0]
let notchH = max(screen.safeAreaInsets.top, 32)
var notchW: CGFloat = 190
if let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
    notchW = screen.frame.width - l.width - r.width
}
let size = CGSize(width: 440, height: 370)
let panel = NSPanel(contentRect: CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
    width: size.width, height: size.height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
panel.isOpaque = false
panel.backgroundColor = .clear
panel.hasShadow = false
panel.level = .statusBar
panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
panel.contentView = NSHostingView(rootView: Island(notchW: notchW, notchH: notchH))
panel.setFrame(CGRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
    width: size.width, height: size.height), display: true)
panel.orderFrontRegardless()

let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
item.button?.image = logo(18)
let menu = NSMenu()
menu.addItem(NSMenuItem(title: "Çıkış", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
let gear = NSMenuItem(title: "Ayarlar…", action: #selector(MenuActions.openSettings), keyEquivalent: ",")
gear.target = menuActions
menu.insertItem(gear, at: 0)
item.menu = menu

_ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
_ = CGRequestScreenCaptureAccess()
startTrackpad()
startClicks()
Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in checkPasteboard() }
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in updateStats() }
Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in updateSong() }
store.requestFullAccessToEvents { ok, _ in DispatchQueue.main.async { if ok { updateCalendar() } } }
Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in updateCalendar() }
app.run()
