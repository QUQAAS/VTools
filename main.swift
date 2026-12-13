import AppKit
import SwiftUI
import IOKit.ps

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
    NSImage(size: NSSize(width: s, height: s), flipped: false) { r in
        NSColor(red: 0, green: 45.0/255, blue: 114.0/255, alpha: 1).setFill()
        NSBezierPath(roundedRect: r, xRadius: s * 0.28, yRadius: s * 0.28).fill()
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: s * 0.68, weight: .heavy),
                                                .foregroundColor: NSColor.white]
        let v = "V" as NSString, z = v.size(withAttributes: a)
        v.draw(at: NSPoint(x: (s - z.width) / 2, y: (s - z.height) / 2), withAttributes: a)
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
        if Date().timeIntervalSince(lastFourTap) < 0.7 { lastFourTap = .distantPast; toggleClips() }
        else { lastFourTap = Date() }
    }
}

func touched(_ pts: [CGPoint]) {
    fourFingers(pts)
    let wasEmpty = fingers.isEmpty
    fingers = pts
    guard pts.count == 1 else { edgeStart = nil; return }
    let p = pts[0]
    if wasEmpty { edgeStart = (p.x < 0.07 || p.x > 0.93) ? p : nil; return }
    guard let s = edgeStart, abs(p.y - s.y) > 0.07 else { return }
    let up = p.y > s.y
    mediaKey(s.x > 0.5 ? (up ? 0 : 1) : (up ? 2 : 3))
    edgeStart = CGPoint(x: s.x, y: p.y)
}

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
    if type == .leftMouseDown {
        if fingers.count == 3 {            // 3 parmak tık = orta tık
            middleDown = true
        } else if let p = fingers.first, fingers.count == 1, p.x < 0.3, p.y < 0.3 {
            clickCount = Date().timeIntervalSince(lastClick) < 0.6 ? clickCount + 1 : 1
            lastClick = Date()
            if clickCount == 3 { clickCount = 0; screenshot() }
        } else { clickCount = 0 }
    }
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
                if player state is playing then return (name of current track) & linefeed & (artist of current track)
                return ""
            end tell
            """)?.stringValue, !r.isEmpty else { continue }
        let parts = r.components(separatedBy: "\n")
        live.title = parts[0]
        live.artist = parts.count > 1 ? parts[1] : ""
        guard r != trackKey else { return }
        trackKey = r
        live.cover = nil
        if name == "Music" {
            if let d = script("tell application \"Music\" to get raw data of artwork 1 of current track")?.data {
                live.cover = NSImage(data: d)
            }
        } else if let u = script("tell application \"Spotify\" to get artwork url of current track")?.stringValue,
                  let url = URL(string: u) {
            URLSession.shared.dataTask(with: url) { d, _, _ in
                DispatchQueue.main.async { if trackKey == r, let d = d { live.cover = NSImage(data: d) } }
            }.resume()
        }
        return
    }
    live.title = nil; live.cover = nil; trackKey = ""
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
        let active = l.title != nil || l.timerEnd != nil
        VStack(spacing: 10) {
            HStack {
                if !open && active {
                    if l.title != nil { cover.frame(width: 24, height: 24).cornerRadius(6) }
                    Spacer()
                    if let e = l.timerEnd { left(e).font(.system(size: 11)).frame(width: 40) }
                    else { Wave(color: coverColor(l.cover)) }
                }
            }
            .padding(.horizontal, 12)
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
                HStack(spacing: 28) {
                    ForEach([(18, "backward.fill"), (16, "playpause.fill"), (17, "forward.fill")], id: \.0) { k, icon in
                        Button { mediaKey(k) } label: { Image(systemName: icon).font(.title3) }.buttonStyle(.plain)
                    }
                }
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
        .frame(width: open ? 360 : (active ? notchW + 90 : notchW))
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
let size = CGSize(width: 440, height: 270)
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
item.menu = menu

_ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
_ = CGRequestScreenCaptureAccess()
startTrackpad()
startClicks()
Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in checkPasteboard() }
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in updateStats() }
Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in updateSong() }
app.run()
