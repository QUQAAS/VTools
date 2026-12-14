import AppKit
import SwiftUI
import IOKit.ps
import EventKit
import ServiceManagement
import Combine

final class Model: ObservableObject {
    @Published var hover = false
    @Published var message: String? = nil
    @Published var peek: String? = nil
    var peekEnd: DispatchWorkItem?
    var islandSize = CGSize.zero   // ekranda görünen siyah alanın boyutu
    func showPeek(_ t: String) {
        peekEnd?.cancel()
        peek = t
        let end = DispatchWorkItem { [weak self] in self?.peek = nil }
        peekEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + Marquee.duration(t) + 0.3, execute: end)
    }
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
    let img = NSImage(size: NSSize(width: s, height: s), flipped: false) { _ in
        guard let c = NSGraphicsContext.current?.cgContext else { return false }
        let line = CGMutablePath()
        line.addLines(between: [CGPoint(x: s * 0.2, y: s * 0.78), CGPoint(x: s * 0.5, y: s * 0.22), CGPoint(x: s * 0.8, y: s * 0.78)])
        let v = line.copy(strokingWithWidth: s * 0.22, lineCap: .round, lineJoin: .round, miterLimit: 10)
        c.addPath(v); c.setFillColor(NSColor.black.cgColor); c.fillPath()
        return true
    }
    img.isTemplate = true
    return img
}

var shotPanel: NSPanel?
var shotTimer: Timer?
func showShot(_ img: NSImage) {
    shotPanel?.orderOut(nil)
    let view = VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
            Image(nsImage: logo(22))
            Text(T("screenshotAct")).font(.headline)
        }
        Image(nsImage: img).resizable().scaledToFit().frame(width: 240, height: 150)
        Text(T("copied")).font(.caption).foregroundColor(.secondary)
    }
    .padding(14)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.12)))
    .fontDesign(.rounded)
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
        model.show(T("screenPerm"))
        return
    }
    shotPanel?.orderOut(nil)
    let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH.mm.ss"
    let dir = NSHomeDirectory() + "/Desktop/Ekran Görüntüleri"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let path = dir + "/Ekran_\(f.string(from: Date())).png"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = [path]
    p.terminationHandler = { _ in
        DispatchQueue.main.async {
            guard let img = NSImage(contentsOfFile: path) else { model.show(T("noImage")); return }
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
    let images = history.items.indices.filter { history.items[$0].image != nil }
    if images.count > 5, let last = images.last { history.items.remove(at: last) }
    if history.items.count > 30 { history.items.removeLast() }
}

var clipPanel: NSPanel?
func copyClip(_ c: Clip) {
    let pb = NSPasteboard.general
    pb.clearContents()
    if let t = c.text { pb.setString(t, forType: .string) }
    else if let i = c.image { pb.writeObjects([i]) }
    clipPanel?.orderOut(nil); clipPanel = nil
    model.show(T("copied"))
}

struct ClipList: View {
    @ObservedObject var h = history
    @ObservedObject var p = prefs
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(nsImage: logo(22))
                Text(T("clipboard")).font(.headline)
                Spacer()
                Button(T("clear")) { h.items = []; clipPanel?.orderOut(nil); clipPanel = nil }
                Button(T("close")) { clipPanel?.orderOut(nil); clipPanel = nil }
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
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
    .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.white.opacity(0.12)))
    .fontDesign(.rounded)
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
    @Published var peek: Bool { didSet { d.set(peek, forKey: "peek") } }
    @Published var kbdSpeed: Double { didSet { d.set(kbdSpeed, forKey: "kbdSpeed") } }
    @Published var step: Double { didSet { d.set(step, forKey: "step") } }
    @Published var edge: Double { didSet { d.set(edge, forKey: "edge") } }
    @Published var corner: Double { didSet { d.set(corner, forKey: "corner") } }
    @Published var taps: Int { didSet { d.set(taps, forKey: "taps") } }
    @Published var guardMode: Int { didSet { d.set(guardMode, forKey: "guard") } }
    @Published var lang: String { didSet { d.set(lang, forKey: "lang") } }
    @Published var sizes: [String: [Double]] { didSet { d.set(sizes, forKey: "sizes") } }
    init() {
        zones = d.dictionary(forKey: "zones") as? [String: String] ?? ["bl": "screenshot", "left": "bright", "right": "volume", "three": "middle", "four": "clipboard"]
        apps = d.dictionary(forKey: "apps") as? [String: String] ?? [:]
        peek = d.object(forKey: "peek") as? Bool ?? true
        kbdSpeed = d.object(forKey: "kbdSpeed") as? Double ?? 2.5
        step = d.object(forKey: "step") as? Double ?? 0.07
        edge = d.object(forKey: "edge") as? Double ?? 0.06
        corner = d.object(forKey: "corner") as? Double ?? 0.22
        taps = d.object(forKey: "taps") as? Int ?? 3
        guardMode = d.integer(forKey: "guard")
        lang = d.string(forKey: "lang") ?? "auto"
        sizes = d.dictionary(forKey: "sizes") as? [String: [Double]] ?? [:]
    }
}
let prefs = Prefs()

// ---------- Diller ----------
// Sıra: en, tr, es, fr, de, pt, ru, ar, zh, ja, hi
struct Lang: Identifiable { let id: String; let name: String }
let langs = [Lang(id: "en", name: "English"), Lang(id: "tr", name: "Türkçe"), Lang(id: "es", name: "Español"),
             Lang(id: "fr", name: "Français"), Lang(id: "de", name: "Deutsch"), Lang(id: "pt", name: "Português"),
             Lang(id: "ru", name: "Русский"), Lang(id: "ar", name: "العربية"), Lang(id: "zh", name: "中文"),
             Lang(id: "ja", name: "日本語"), Lang(id: "hi", name: "हिन्दी")]

// Mac'in dili destekleniyorsa o, değilse İngilizce
func systemLang() -> String {
    let c = String((Locale.preferredLanguages.first ?? "en").prefix(2))
    return langs.contains { $0.id == c } ? c : "en"
}
extension Prefs {
    var code: String { lang == "auto" ? systemLang() : lang }
    func act(_ k: String) -> String {
        zones[k] ?? (["top": "songswipe", "top_h": "stopmusic", "bottom": "kbd"][k] ?? "none")
    }
    // Bölge boyutu: genişlik ve yükseklik, trackpad'in 0...1 oranı olarak
    func size(_ z: String) -> (w: CGFloat, h: CGFloat) {
        if let v = sizes[z], v.count == 2 { return (CGFloat(v[0]), CGFloat(v[1])) }
        if z == "top" { return (0.85, 0.2) }
        if z == "bottom" { return (0.5, 0.14) }
        if z == "left" || z == "right" { return (CGFloat(edge), 1.0) }
        return (CGFloat(corner), CGFloat(corner * 1.4))
    }
}

func T(_ k: String) -> String {
    guard let a = strings[k] else { return k }
    let i = langs.firstIndex { $0.id == prefs.code } ?? 0
    return i < a.count ? a[i] : a[0]
}

let strings: [String: [String]] = [
    "songSwipe": ["Swipe: next/previous song", "Kaydır: sonraki/önceki şarkı", "Deslizar: siguiente/anterior", "Balayer : suivant/précédent", "Wischen: nächster/vorheriger Titel", "Deslizar: próxima/anterior", "Смахивание: след./пред. трек", "اسحب: التالية/السابقة", "滑动：下一首/上一首", "スワイプ：次の曲/前の曲", "स्वाइप: अगला/पिछला गाना"],
    "stopMusic": ["Pause/resume music", "Müziği durdur/devam ettir", "Pausar/reanudar música", "Pause/reprise de la musique", "Musik pausieren/fortsetzen", "Pausar/retomar música", "Пауза/продолжить музыку", "إيقاف الموسيقى مؤقتًا/استئنافها", "暂停/继续音乐", "音楽を一時停止/再開", "संगीत रोकें/फिर चलाएँ"],
    "quitMusic": ["Quit music app", "Müzik uygulamasını kapat", "Cerrar app de música", "Quitter l'app musique", "Musik-App beenden", "Fechar app de música", "Закрыть музыкальное приложение", "إغلاق تطبيق الموسيقى", "退出音乐应用", "音楽アプリを終了", "संगीत ऐप बंद करें"],
    "topStrip": ["Top strip", "Üst şerit", "Franja superior", "Bande supérieure", "Oberer Streifen", "Faixa superior", "Верхняя полоса", "الشريط العلوي", "顶部区域", "上部ストリップ", "ऊपरी पट्टी"],
    "bottomStrip": ["Bottom strip", "Alt şerit", "Franja inferior", "Bande inférieure", "Unterer Streifen", "Faixa inferior", "Нижняя полоса", "الشريط السفلي", "底部区域", "下部ストリップ", "निचली पट्टी"],
    "songPeek": ["Show song name when it changes", "Şarkı değişince adını göster", "Mostrar el nombre al cambiar de canción", "Afficher le titre au changement de chanson", "Titel bei Liedwechsel anzeigen", "Mostrar o nome ao mudar de música", "Показывать название при смене трека", "إظهار اسم الأغنية عند تغييرها", "切歌时显示歌名", "曲が変わったら曲名を表示", "गाना बदलने पर नाम दिखाएँ"],
    "kbdSens": ["Keyboard light sensitivity", "Klavye ışığı hassasiyeti", "Sensibilidad de la luz del teclado", "Sensibilité du rétroéclairage", "Empfindlichkeit Tastaturlicht", "Sensibilidade da luz do teclado", "Чувствительность подсветки", "حساسية إضاءة لوحة المفاتيح", "键盘背光灵敏度", "キーボードライトの感度", "कीबोर्ड लाइट संवेदनशीलता"],
    "general": ["General", "Genel"], "holdPress": ["Triple tap", "3 kez dokun"], "addEvent": ["Add event", "Etkinlik ekle"], "eventTitle": ["Title", "Başlık"],
    "date": ["Date", "Tarih"], "save": ["Save", "Kaydet"],
    "volUp": ["Volume up", "Sesi artır", "Subir volumen", "Volume +", "Lauter", "Aumentar volume", "Громче", "رفع الصوت", "调高音量", "音量を上げる", "आवाज़ बढ़ाएँ"],
    "volDown": ["Volume down", "Sesi azalt", "Bajar volumen", "Volume −", "Leiser", "Diminuir volume", "Тише", "خفض الصوت", "调低音量", "音量を下げる", "आवाज़ घटाएँ"],
    "brightUp": ["Brightness up", "Parlaklığı artır", "Más brillo", "Luminosité +", "Heller", "Mais brilho", "Ярче", "زيادة السطوع", "调高亮度", "明るくする", "चमक बढ़ाएँ"],
    "brightDown": ["Brightness down", "Parlaklığı azalt", "Menos brillo", "Luminosité −", "Dunkler", "Menos brilho", "Темнее", "خفض السطوع", "调低亮度", "暗くする", "चमक घटाएँ"],
    "kbdUp": ["Keyboard light up", "Klavye ışığını artır", "Más luz del teclado", "Rétroéclairage +", "Tastaturlicht heller", "Mais luz do teclado", "Подсветка клавиатуры ярче", "زيادة إضاءة لوحة المفاتيح", "调亮键盘背光", "キーボードを明るく", "कीबोर्ड लाइट बढ़ाएँ"],
    "kbdDown": ["Keyboard light down", "Klavye ışığını azalt", "Menos luz del teclado", "Rétroéclairage −", "Tastaturlicht dunkler", "Menos luz do teclado", "Подсветка клавиатуры тусклее", "خفض إضاءة لوحة المفاتيح", "调暗键盘背光", "キーボードを暗く", "कीबोर्ड लाइट घटाएँ"],
    "prevSong": ["Previous song", "Önceki şarkı", "Canción anterior", "Chanson précédente", "Vorheriger Titel", "Música anterior", "Предыдущий трек", "الأغنية السابقة", "上一首", "前の曲", "पिछला गाना"],
    "micMute": ["Mute microphone", "Mikrofonu sustur", "Silenciar micrófono", "Couper le micro", "Mikrofon stumm", "Silenciar microfone", "Выключить микрофон", "كتم الميكروفون", "麦克风静音", "マイクをミュート", "माइक म्यूट करें"],
    "darkMode": ["Toggle dark mode", "Karanlık modu aç/kapat", "Alternar modo oscuro", "Basculer le mode sombre", "Dunkelmodus umschalten", "Alternar modo escuro", "Тёмная тема вкл/выкл", "تبديل الوضع الداكن", "切换深色模式", "ダークモード切替", "डार्क मोड बदलें"],
    "lockScreen": ["Lock screen", "Ekranı kilitle", "Bloquear pantalla", "Verrouiller l'écran", "Bildschirm sperren", "Bloquear tela", "Заблокировать экран", "قفل الشاشة", "锁定屏幕", "画面をロック", "स्क्रीन लॉक करें"],
    "openPerms": ["Open privacy settings", "Gizlilik ayarlarını aç", "Abrir ajustes de privacidad", "Ouvrir les réglages de confidentialité", "Datenschutzeinstellungen öffnen", "Abrir ajustes de privacidade", "Открыть настройки конфиденциальности", "فتح إعدادات الخصوصية", "打开隐私设置", "プライバシー設定を開く", "गोपनीयता सेटिंग्स खोलें"],
    "soft": ["Light tap", "Hafif dokunuş", "Toque suave", "Toucher léger", "Leichtes Tippen", "Toque leve", "Лёгкое касание", "لمسة خفيفة", "轻触", "軽くタップ", "हल्का टैप"],
    "hard": ["Hard click", "Sert basış", "Clic fuerte", "Clic appuyé", "Fester Klick", "Clique firme", "Сильное нажатие", "ضغطة قوية", "用力按压", "強く押す", "ज़ोर से दबाएँ"],
    "width": ["Width", "Genişlik", "Ancho", "Largeur", "Breite", "Largura", "Ширина", "العرض", "宽度", "幅", "चौड़ाई"],
    "height": ["Height", "Yükseklik", "Alto", "Hauteur", "Höhe", "Altura", "Высота", "الارتفاع", "高度", "高さ", "ऊँचाई"],
    "editorHint": ["Select an area and drag the dot to resize it", "Bir bölge seç, noktayı sürükleyerek boyutunu ayarla", "Elige una zona y arrastra el punto para cambiar su tamaño", "Choisissez une zone et faites glisser le point pour la redimensionner", "Bereich wählen und den Punkt zum Ändern der Größe ziehen", "Escolha uma área e arraste o ponto para redimensionar", "Выберите область и перетащите точку, чтобы изменить размер", "اختر منطقة واسحب النقطة لتغيير حجمها", "选择区域并拖动圆点调整大小", "エリアを選び、ドットをドラッグしてサイズを変更", "क्षेत्र चुनें और आकार बदलने के लिए बिंदु खींचें"],
    "gestures": ["Gestures", "Hareketler", "Gestos", "Gestes", "Gesten", "Gestos", "Жесты", "الإيماءات", "手势", "ジェスチャー", "जेस्चर"],
    "swipeAction": ["Swipe action", "Kaydırma işlemi", "Acción al deslizar", "Action au balayage", "Wischaktion", "Ação ao deslizar", "Действие при смахивании", "إجراء السحب", "滑动操作", "スワイプ操作", "स्वाइप क्रिया"],
    "reset": ["Reset sizes", "Boyutları sıfırla", "Restablecer tamaños", "Réinitialiser les tailles", "Größen zurücksetzen", "Redefinir tamanhos", "Сбросить размеры", "إعادة ضبط الأحجام", "重置大小", "サイズをリセット", "आकार रीसेट करें"],
    "settings": ["Settings", "Ayarlar", "Ajustes", "Réglages", "Einstellungen", "Ajustes", "Настройки", "الإعدادات", "设置", "設定", "सेटिंग्स"],
    "quit": ["Quit", "Çıkış", "Salir", "Quitter", "Beenden", "Sair", "Выйти", "إنهاء", "退出", "終了", "बाहर निकलें"],
    "clipboard": ["Clipboard", "Pano", "Portapapeles", "Presse-papiers", "Zwischenablage", "Área de transferência", "Буфер обмена", "الحافظة", "剪贴板", "クリップボード", "क्लिपबोर्ड"],
    "clear": ["Clear", "Temizle", "Borrar", "Effacer", "Löschen", "Limpar", "Очистить", "مسح", "清除", "消去", "साफ़ करें"],
    "close": ["Close", "Kapat", "Cerrar", "Fermer", "Schließen", "Fechar", "Закрыть", "إغلاق", "关闭", "閉じる", "बंद करें"],
    "copied": ["Copied, paste with ⌘V", "Kopyalandı, ⌘V ile yapıştır", "Copiado, pega con ⌘V", "Copié, collez avec ⌘V", "Kopiert, mit ⌘V einfügen", "Copiado, cole com ⌘V", "Скопировано, вставьте ⌘V", "تم النسخ، الصق بـ ⌘V", "已复制，按 ⌘V 粘贴", "コピーしました。⌘V で貼り付け", "कॉपी हो गया, ⌘V से पेस्ट करें"],
    "screenPerm": ["Allow Screen Recording, then reopen VTools", "Ekran Kaydı izni ver, VTools'u yeniden aç", "Permite la grabación de pantalla y reabre VTools", "Autorisez l'enregistrement de l'écran puis rouvrez VTools", "Bildschirmaufnahme erlauben und VTools neu öffnen", "Permita a gravação de tela e reabra o VTools", "Разрешите запись экрана и перезапустите VTools", "اسمح بتسجيل الشاشة ثم أعد فتح VTools", "请允许屏幕录制，然后重新打开 VTools", "画面収録を許可して VTools を再起動してください", "स्क्रीन रिकॉर्डिंग की अनुमति दें और VTools फिर खोलें"],
    "noImage": ["Couldn't capture the image", "Görüntü alınamadı", "No se pudo capturar la imagen", "Impossible de capturer l'image", "Bild konnte nicht aufgenommen werden", "Não foi possível capturar a imagem", "Не удалось сделать снимок", "تعذّر التقاط الصورة", "无法截取图像", "画像を取得できませんでした", "छवि नहीं ली जा सकी"],
    "awakeOff": ["Keep awake is off", "Uyanık tutma kapalı", "Mantener activo desactivado", "Maintien éveillé désactivé", "Wachhalten ist aus", "Manter ativo desativado", "Режим бодрствования выключен", "تم إيقاف إبقاء الجهاز نشطًا", "已关闭保持唤醒", "スリープ防止オフ", "जागृत रखना बंद"],
    "awakeOn": ["Mac will stay awake", "Mac uyanık kalacak", "El Mac permanecerá activo", "Le Mac restera éveillé", "Der Mac bleibt wach", "O Mac ficará ativo", "Mac не будет засыпать", "سيبقى الـ Mac نشطًا", "Mac 将保持唤醒", "Mac はスリープしません", "Mac जागता रहेगा"],
    "noTrackpad": ["Couldn't read the trackpad", "Trackpad okunamadı", "No se pudo leer el trackpad", "Impossible de lire le trackpad", "Trackpad nicht lesbar", "Não foi possível ler o trackpad", "Не удалось считать трекпад", "تعذّرت قراءة لوحة اللمس", "无法读取触控板", "トラックパッドを読み取れません", "ट्रैकपैड नहीं पढ़ा जा सका"],
    "accPerm": ["Allow Accessibility, then reopen", "Erişilebilirlik izni ver, yeniden aç", "Permite Accesibilidad y reabre la app", "Autorisez l'accessibilité puis rouvrez l'app", "Bedienungshilfen erlauben und neu öffnen", "Permita Acessibilidade e reabra o app", "Разрешите универсальный доступ и перезапустите", "اسمح بإمكانية الوصول ثم أعد فتح التطبيق", "请允许辅助功能，然后重新打开", "アクセシビリティを許可して再起動してください", "एक्सेसिबिलिटी की अनुमति दें और फिर खोलें"],
    "timeUp": ["Time's up", "Süre doldu", "Se acabó el tiempo", "Temps écoulé", "Zeit abgelaufen", "Tempo esgotado", "Время вышло", "انتهى الوقت", "时间到", "時間です", "समय समाप्त"],
    "noEvents": ["No upcoming events", "Yaklaşan etkinlik yok", "Sin eventos próximos", "Aucun événement à venir", "Keine anstehenden Termine", "Nenhum evento próximo", "Нет предстоящих событий", "لا أحداث قادمة", "没有即将到来的事件", "予定はありません", "कोई आगामी इवेंट नहीं"],
    "allDay": ["all day", "tüm gün", "todo el día", "toute la journée", "ganztägig", "dia inteiro", "весь день", "طوال اليوم", "全天", "終日", "पूरे दिन"],
    "battery": ["Battery", "Pil", "Batería", "Batterie", "Akku", "Bateria", "Заряд", "البطارية", "电池", "バッテリー", "बैटरी"],
    "min": ["min", "dk", "min", "min", "Min.", "min", "мин", "د", "分钟", "分", "मिनट"],
    "cancel": ["Cancel", "İptal", "Cancelar", "Annuler", "Abbrechen", "Cancelar", "Отмена", "إلغاء", "取消", "キャンセル", "रद्द करें"],
    "noMusic": ["Nothing playing", "Müzik çalmıyor", "Nada en reproducción", "Rien en lecture", "Keine Wiedergabe", "Nada tocando", "Ничего не играет", "لا يوجد تشغيل", "未在播放", "再生していません", "कुछ नहीं बज रहा"],
    "keyboard": ["Keyboard backlight", "Klavye parlaklığı", "Luz del teclado", "Rétroéclairage du clavier", "Tastaturbeleuchtung", "Luz do teclado", "Подсветка клавиатуры", "إضاءة لوحة المفاتيح", "键盘背光", "キーボードの明るさ", "कीबोर्ड बैकलाइट"],
    "topLeft": ["Top left", "Sol üst", "Arriba izquierda", "Haut gauche", "Oben links", "Superior esquerdo", "Сверху слева", "أعلى اليسار", "左上", "左上", "ऊपर बाएँ"],
    "topRight": ["Top right", "Sağ üst", "Arriba derecha", "Haut droit", "Oben rechts", "Superior direito", "Сверху справа", "أعلى اليمين", "右上", "右上", "ऊपर दाएँ"],
    "leftEdge": ["Left edge", "Sol kenar", "Borde izquierdo", "Bord gauche", "Linker Rand", "Borda esquerda", "Левый край", "الحافة اليسرى", "左边缘", "左端", "बायाँ किनारा"],
    "rightEdge": ["Right edge", "Sağ kenar", "Borde derecho", "Bord droit", "Rechter Rand", "Borda direita", "Правый край", "الحافة اليمنى", "右边缘", "右端", "दायाँ किनारा"],
    "bottomLeft": ["Bottom left", "Sol alt", "Abajo izquierda", "Bas gauche", "Unten links", "Inferior esquerdo", "Снизу слева", "أسفل اليسار", "左下", "左下", "नीचे बाएँ"],
    "bottomRight": ["Bottom right", "Sağ alt", "Abajo derecha", "Bas droit", "Unten rechts", "Inferior direito", "Снизу справа", "أسفل اليمين", "右下", "右下", "नीचे दाएँ"],
    "threeTap": ["3-finger click", "3 parmak tık", "Clic con 3 dedos", "Clic à 3 doigts", "3-Finger-Klick", "Clique com 3 dedos", "Клик тремя пальцами", "نقر بثلاث أصابع", "三指点按", "3本指クリック", "तीन उंगली क्लिक"],
    "fourTap": ["4-finger double tap", "4 parmak çift dokunuş", "Doble toque con 4 dedos", "Double toucher à 4 doigts", "4-Finger-Doppeltipp", "Toque duplo com 4 dedos", "Двойное касание четырьмя пальцами", "نقرتان بأربعة أصابع", "四指双击", "4本指ダブルタップ", "चार उंगली डबल टैप"],
    "none": ["None", "Boş", "Ninguna", "Aucune", "Keine", "Nenhuma", "Нет", "لا شيء", "无", "なし", "कोई नहीं"],
    "volume": ["Volume", "Ses", "Volumen", "Volume", "Lautstärke", "Volume", "Громкость", "مستوى الصوت", "音量", "音量", "आवाज़"],
    "brightness": ["Brightness", "Parlaklık", "Brillo", "Luminosité", "Helligkeit", "Brilho", "Яркость", "السطوع", "亮度", "明るさ", "चमक"],
    "screenshotAct": ["Screenshot", "Ekran görüntüsü", "Captura de pantalla", "Capture d'écran", "Bildschirmfoto", "Captura de tela", "Снимок экрана", "لقطة الشاشة", "截屏", "スクリーンショット", "स्क्रीनशॉट"],
    "playPause": ["Play/Pause", "Oynat/Durdur", "Reproducir/Pausar", "Lecture/Pause", "Wiedergabe/Pause", "Reproduzir/Pausar", "Пуск/Пауза", "تشغيل/إيقاف مؤقت", "播放/暂停", "再生/一時停止", "चलाएँ/रोकें"],
    "nextSong": ["Next song", "Sonraki şarkı", "Siguiente canción", "Chanson suivante", "Nächster Titel", "Próxima música", "Следующий трек", "الأغنية التالية", "下一首", "次の曲", "अगला गाना"],
    "mute": ["Mute", "Sessize al", "Silenciar", "Couper le son", "Stummschalten", "Silenciar", "Без звука", "كتم الصوت", "静音", "ミュート", "म्यूट करें"],
    "displayOff": ["Turn off display", "Ekranı kapat", "Apagar pantalla", "Éteindre l'écran", "Bildschirm ausschalten", "Desligar a tela", "Выключить экран", "إطفاء الشاشة", "关闭显示器", "ディスプレイをオフ", "स्क्रीन बंद करें"],
    "keepAwake": ["Keep awake", "Uyanık tut", "Mantener activo", "Rester éveillé", "Wach halten", "Manter ativo", "Не засыпать", "إبقاء نشطًا", "保持唤醒", "スリープ防止", "जागृत रखें"],
    "openApp": ["Open app…", "Uygulama aç…", "Abrir app…", "Ouvrir une app…", "App öffnen…", "Abrir app…", "Открыть приложение…", "فتح تطبيق…", "打开应用…", "アプリを開く…", "ऐप खोलें…"],
    "middleClick": ["Middle click", "Orta tık", "Clic central", "Clic central", "Mittelklick", "Clique do meio", "Средняя кнопка", "النقر الأوسط", "中键点按", "中クリック", "मध्य क्लिक"],
    "trackpad": ["Trackpad", "Trackpad", "Trackpad", "Trackpad", "Trackpad", "Trackpad", "Трекпад", "لوحة اللمس", "触控板", "トラックパッド", "ट्रैकपैड"],
    "sensitivity": ["Sensitivity", "Hassasiyet", "Sensibilidad", "Sensibilité", "Empfindlichkeit", "Sensibilidade", "Чувствительность", "الحساسية", "灵敏度", "感度", "संवेदनशीलता"],
    "about": ["About", "Hakkında", "Acerca de", "À propos", "Info", "Sobre", "О программе", "حول", "关于", "情報", "जानकारी"],
    "language": ["Language", "Dil", "Idioma", "Langue", "Sprache", "Idioma", "Язык", "اللغة", "语言", "言語", "भाषा"],
    "langAuto": ["Automatic (Mac language)", "Otomatik (Mac dili)", "Automático (idioma del Mac)", "Automatique (langue du Mac)", "Automatisch (Mac-Sprache)", "Automático (idioma do Mac)", "Автоматически (язык Mac)", "تلقائي (لغة الـ Mac)", "自动（跟随 Mac 语言）", "自動（Macの言語）", "स्वचालित (Mac की भाषा)"],
    "sliderSpeed": ["Volume/brightness: fast ↔ slow", "Ses/parlaklık: hızlı ↔ yavaş", "Volumen/brillo: rápido ↔ lento", "Volume/luminosité : rapide ↔ lent", "Lautstärke/Helligkeit: schnell ↔ langsam", "Volume/brilho: rápido ↔ lento", "Громкость/яркость: быстро ↔ медленно", "الصوت/السطوع: سريع ↔ بطيء", "音量/亮度：快 ↔ 慢", "音量/明るさ：速い ↔ 遅い", "आवाज़/चमक: तेज़ ↔ धीमा"],
    "sliderEdge": ["Edge width", "Kenar genişliği", "Ancho del borde", "Largeur du bord", "Randbreite", "Largura da borda", "Ширина края", "عرض الحافة", "边缘宽度", "端の幅", "किनारे की चौड़ाई"],
    "sliderCorner": ["Corner size", "Köşe büyüklüğü", "Tamaño de esquina", "Taille du coin", "Eckengröße", "Tamanho do canto", "Размер угла", "حجم الزاوية", "角落大小", "コーナーの大きさ", "कोने का आकार"],
    "tapsCount": ["Taps on corner", "Köşeye dokunma sayısı", "Toques en la esquina", "Appuis sur le coin", "Tipps auf die Ecke", "Toques no canto", "Касаний по углу", "عدد النقرات على الزاوية", "点按角落次数", "コーナーのタップ回数", "कोने पर टैप की संख्या"],
    "edgeLock": ["Edge lock", "Kenar kilidi", "Bloqueo de borde", "Verrouillage du bord", "Randsperre", "Bloqueio de borda", "Блокировка края", "قفل الحافة", "边缘锁定", "端のロック", "किनारा लॉक"],
    "guard0": ["Wait briefly, then swipe", "Kısa bekle, sonra kaydır", "Espera un poco y desliza", "Patientez puis balayez", "Kurz warten, dann wischen", "Espere um pouco e deslize", "Подождите и проведите", "انتظر قليلًا ثم اسحب", "稍等后滑动", "少し待ってからスワイプ", "थोड़ा रुकें, फिर स्वाइप करें"],
    "guard1": ["While holding Fn", "Fn basılıyken", "Mientras pulsas Fn", "En maintenant Fn", "Bei gedrückter Fn-Taste", "Segurando Fn", "При нажатой Fn", "أثناء الضغط على Fn", "按住 Fn 时", "Fn を押している間", "Fn दबाए रखते हुए"],
    "guard2": ["No lock", "Kilit yok", "Sin bloqueo", "Aucun verrouillage", "Keine Sperre", "Sem bloqueio", "Без блокировки", "بدون قفل", "无锁定", "ロックなし", "कोई लॉक नहीं"],
    "login": ["Launch at login", "Mac açılınca başlat", "Abrir al iniciar sesión", "Lancer à l'ouverture de session", "Beim Anmelden starten", "Abrir ao iniciar sessão", "Запускать при входе", "التشغيل عند تسجيل الدخول", "登录时启动", "ログイン時に起動", "लॉगिन पर शुरू करें"],
]

var awake: Process?
func run(_ zone: String) {
    switch prefs.act(zone) {
    case "screenshot": screenshot()
    case "clipboard": toggleClips()
    case "playpause": control("playpause", 16)
    case "next": control("next track", 17)
    case "mute": mediaKey(7)
    case "mission": NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Mission Control.app"))
    case "sleep": _ = try? Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["displaysleepnow"])
    case "awake":
        if let p = awake { p.terminate(); awake = nil; model.show(T("awakeOff")) }
        else {
            awake = try? Process.run(URL(fileURLWithPath: "/usr/bin/caffeinate"), arguments: ["-di", "-w", "\(getpid())"])
            model.show(T("awakeOn"))
        }
    case "app": if let a = prefs.apps[zone] { NSWorkspace.shared.open(URL(fileURLWithPath: a)) }
    case "stopmusic": control("playpause", 16)
    case "quitmusic":
        if let pl = live.player, isBrowser(pl) { youtubeDo(pl, "v.pause()"); updateSong() }
        else if let pl = live.player { _ = script("tell application \"\(pl)\" to quit"); updateSong() }
    case "volup": mediaKey(0)
    case "voldown": mediaKey(1)
    case "brightup": mediaKey(2)
    case "brightdown": mediaKey(3)
    case "kbdup": kbdStep(true)
    case "kbddown": kbdStep(false)
    case "prev": control("previous track", 18)
    case "mic": _ = script("set v to input volume of (get volume settings)\nif v > 0 then\nset volume input volume 0\nelse\nset volume input volume 100\nend if")
    case "dark": _ = script("tell application \"System Events\" to tell appearance preferences to set dark mode to not dark mode")
    case "lock": _ = script("tell application \"System Events\" to keystroke \"q\" using {control down, command down}")
    case "spotlight": _ = script("tell application \"System Events\" to keystroke \" \" using command down")
    default: break
    }
}

func cornerZone(_ p: CGPoint) -> String? {
    for z in ["tl", "tr", "bl", "br"] {
        let sz = prefs.size(z)
        let inX = z.hasSuffix("l") ? p.x < sz.w : p.x > 1 - sz.w
        let inY = z.hasPrefix("b") ? p.y < sz.h : p.y > 1 - sz.h
        if inX && inY { return z }
    }
    return nil
}

func edgeHit(_ p: CGPoint) -> Bool {
    let l = prefs.size("left"), r = prefs.size("right")
    if p.x < l.w && abs(p.y - 0.5) < l.h / 2 { return true }
    if p.x > 1 - r.w && abs(p.y - 0.5) < r.h / 2 { return true }
    return bottomHit(p)
}

// Köşe yalnızca bir işlem atanmışsa şeridi keser
func busyCorner(_ p: CGPoint) -> Bool {
    guard let c = cornerZone(p) else { return false }
    return prefs.act(c) != "none" || prefs.act(c + "_h") != "none"
}

func bottomHit(_ p: CGPoint) -> Bool {
    let b = prefs.size("bottom")
    return abs(p.x - 0.5) < b.w / 2 && p.y < b.h && !busyCorner(p)
}

func topHit(_ p: CGPoint) -> Bool {
    let t = prefs.size("top")
    return abs(p.x - 0.5) < t.w / 2 && p.y > 1 - t.h && !busyCorner(p)
}

var cornerStart: (time: Date, zone: String, point: CGPoint)? = nil
var lastZone = ""
func cornerTap(_ pts: [CGPoint]) {
    if pts.count == 1 {
        let p = pts[0]
        if fingers.isEmpty {
            if let z = cornerZone(p) { cornerStart = (Date(), z, p) } else { cornerStart = nil }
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
var edgeZone = ""
func edgeSwipe(_ pts: [CGPoint]) {
    guard pts.count == 1, let p = pts.first else { edgeStart = nil; armed = false; return }
    if fingers.isEmpty {
        edgeStart = edgeHit(p) ? p : nil
        edgeZone = bottomHit(p) ? "bottom" : (p.x > 0.5 ? "right" : "left")
        edgeSince = Date(); armed = false
        return
    }
    guard let s = edgeStart else { return }
    let action = prefs.act(edgeZone)
    if action == "none" { return }
    if !armed {
        switch prefs.guardMode {
        case 0:
            if Date().timeIntervalSince(edgeSince) < (edgeZone == "bottom" ? 0.15 : 0.3) {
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
    // alt şerit yatay, kenarlar dikey kayar
    let flat = edgeZone == "bottom"
    let delta = flat ? p.x - s.x : p.y - s.y
    if action == "kbd" {
        guard abs(delta) > 0.008 else { return }
        kbdMove(Float(delta) * Float(prefs.kbdSpeed))
    } else {
        guard abs(delta) > prefs.step else { return }
        adjust(action, delta > 0)
    }
    edgeStart = flat ? CGPoint(x: p.x, y: s.y) : CGPoint(x: s.x, y: p.y)
}

func adjust(_ action: String, _ up: Bool) {
    if action == "kbd" { kbdStep(up) }
    else { mediaKey(action == "volume" ? (up ? 0 : 1) : (up ? 2 : 3)) }
}

var topStart: CGPoint? = nil
var topTime = Date()
var topDone = false
var topArmed = false
// Üst şerit: yatay kaydır, sonraki/önceki şarkı (ya da ses/parlaklık)
func topSwipe(_ pts: [CGPoint]) {
    guard pts.count == 1, let p = pts.first else { topStart = nil; topDone = false; return }
    let act = prefs.act("top")
    if fingers.isEmpty {
        topStart = (p.y > 0.8 && act != "none" && !edgeHit(p)) ? p : nil
        topTime = Date(); topDone = false; topArmed = false
        return
    }
    guard let s = topStart, !topDone else { return }
    // gezinirken tetiklenmesin: önce parmak sabit beklemeli (ya da Fn modu)
    if !topArmed {
        if prefs.guardMode == 1 {
            if !NSEvent.modifierFlags.contains(.function) { return }
        } else {
            if hypot(p.x - s.x, p.y - s.y) > 0.03 { topStart = nil; return }
            if Date().timeIntervalSince(topTime) < 0.25 { return }
        }
        if CGEventSource.buttonState(.combinedSessionState, button: .left) { return }
        topArmed = true; topStart = p
        frozen = CGEvent(source: nil)?.location ?? .zero
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        return
    }
    CGWarpMouseCursorPosition(frozen)
    if abs(p.y - s.y) > 0.2 { topStart = nil; return }
    let dx = p.x - s.x
    if act == "songswipe" {
        guard abs(dx) > 0.18, abs(dx) > abs(p.y - s.y) * 2,
              !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return }
        topDone = true
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        model.show(dx > 0 ? "⏭" : "⏮")
        control(dx > 0 ? "next track" : "previous track", dx > 0 ? 17 : 18)
    } else {
        guard abs(dx) > prefs.step else { return }
        adjust(act, dx > 0)
        topStart = CGPoint(x: p.x, y: s.y)
    }
}

// Üst ortaya art arda 3 dokunuş (bastırmadan): durdur / devam ettir
var tapStart: (time: Date, point: CGPoint)? = nil
var topTaps = 0
var lastTopTap = Date.distantPast
func topTripleTap(_ pts: [CGPoint]) {
    if pts.count == 1 {
        let p = pts[0]
        if fingers.isEmpty {
            if topHit(p) && abs(p.x - 0.5) < 0.18 { tapStart = (Date(), p) }
            else { tapStart = nil; topTaps = 0 }
        } else if let s = tapStart, hypot(p.x - s.point.x, p.y - s.point.y) > 0.05 {
            tapStart = nil; topTaps = 0
        }
        // bastırıp tıklama dokunuş sayılmaz
        if CGEventSource.buttonState(.combinedSessionState, button: .left) { tapStart = nil; topTaps = 0 }
    } else if pts.count > 1 {
        tapStart = nil; topTaps = 0
    } else if let s = tapStart {
        tapStart = nil
        guard Date().timeIntervalSince(s.time) < 0.3, prefs.act("top_h") != "none" else { topTaps = 0; return }
        topTaps = Date().timeIntervalSince(lastTopTap) < 0.6 ? topTaps + 1 : 1
        lastTopTap = Date()
        if topTaps == 3 {
            topTaps = 0
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            run("top_h")
        }
    }
}

// Klavyede yazarken trackpad hareketleri çalışmaz. Yazı sırasında değen parmak,
// kaldırılana kadar da sayılmaz.
var typingBlocked = false
func isTyping() -> Bool {
    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 0.8
}

func touched(_ pts: [CGPoint]) {
    if isTyping() && !pts.isEmpty { typingBlocked = true }
    if typingBlocked {
        cornerStart = nil; fourStart = nil; tapStart = nil; topTaps = 0; clickCount = 0
        edgeStart = nil; armed = false; topStart = nil; topDone = false
        if pts.isEmpty { typingBlocked = false }
        fingers = pts
        return
    }
    cornerTap(pts)
    fourFingers(pts)
    edgeSwipe(pts)
    topSwipe(pts)
    topTripleTap(pts)
    fingers = pts
}

struct ZonePicker: View {
    @ObservedObject var p = prefs
    let zone: String
    let title: String
    var body: some View {
        let edge = ["left", "right", "top", "bottom"].contains(zone)
        var list = edge ? [("none", T("none")), ("volume", T("volume")), ("bright", T("brightness")), ("kbd", T("keyboard"))]
            : [("none", T("none")), ("screenshot", T("screenshotAct")), ("clipboard", T("clipboard")), ("playpause", T("playPause")),
               ("next", T("nextSong")), ("mute", T("mute")), ("mission", "Mission Control"), ("sleep", T("displayOff")),
               ("awake", T("keepAwake")), ("stopmusic", T("stopMusic")), ("quitmusic", T("quitMusic")), ("prev", T("prevSong")), ("volup", T("volUp")), ("voldown", T("volDown")),
               ("brightup", T("brightUp")), ("brightdown", T("brightDown")), ("kbdup", T("kbdUp")), ("kbddown", T("kbdDown")),
               ("mic", T("micMute")), ("dark", T("darkMode")), ("lock", T("lockScreen")), ("spotlight", "Spotlight"),
               ("app", T("openApp"))]
        if zone == "top" { list.insert(("songswipe", T("songSwipe")), at: 1) }
        if zone == "three" { list.append(("middle", T("middleClick"))) }
        return VStack(spacing: 2) {
            Text(title).font(.caption2).foregroundColor(.secondary)
            Picker("", selection: Binding(get: { p.act(zone) }, set: { v in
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

let kbdClient: NSObject? = {
    _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
    return (NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type)?.init()
}()
let kbdID: UInt64 = {
    let sel = NSSelectorFromString("copyKeyboardBacklightIDs")
    guard let c = kbdClient, c.responds(to: sel),
          let ids = c.perform(sel)?.takeRetainedValue() as? [NSNumber], let first = ids.first else { return 1 }
    return first.uint64Value
}()
func kbdStep(_ up: Bool) {
    if let v = kbdGet(), kbdSet(min(max(v + (up ? 0.0625 : -0.0625), 0), 1)) { return }
    mediaKey(up ? 21 : 22)
}
var kbdAcc: Float = 0
func kbdMove(_ d: Float) {
    if let v = kbdGet(), kbdSet(min(max(v + d, 0), 1)) { return }
    kbdAcc += d * 16
    let k = Int(kbdAcc)
    if k != 0 { for _ in 0..<abs(k) { mediaKey(k > 0 ? 21 : 22) }; kbdAcc -= Float(k) }
}
func kbdGet() -> Float? {
    guard let c = kbdClient else { return nil }
    let sel = NSSelectorFromString("brightnessForKeyboard:")
    guard c.responds(to: sel) else { return nil }
    typealias F = @convention(c) (AnyObject, Selector, UInt64) -> Float
    let imp: IMP = c.method(for: sel)
    return unsafeBitCast(imp, to: F.self)(c, sel, kbdID)
}
func kbdSet(_ v: Float) -> Bool {
    guard let c = kbdClient else { return false }
    let sel = NSSelectorFromString("setBrightness:forKeyboard:")
    guard c.responds(to: sel) else { return false }
    typealias F = @convention(c) (AnyObject, Selector, Float, UInt64) -> Bool
    let imp: IMP = c.method(for: sel)
    return unsafeBitCast(imp, to: F.self)(c, sel, v, kbdID)
}
// Doğrudan ayar çalışmazsa klavye ışığı tuşlarıyla kademe kademe gider
struct KeyboardSlider: View {
    @State var v = Double(kbdGet() ?? 0.5)
    @State var acc = 0.0
    var body: some View {
        Slider(value: Binding(get: { v }, set: { n in
            let old = v
            v = n
            if !kbdSet(Float(n)) {
                acc += (n - old) * 16
                let k = Int(acc)
                if k != 0 { for _ in 0..<abs(k) { mediaKey(k > 0 ? 21 : 22) }; acc -= Double(k) }
            }
        }), in: 0...1)
        .onAppear { if let c = kbdGet() { v = Double(c) } }
    }
}

struct Card<C: View>: View {
    let content: C
    init(@ViewBuilder _ c: () -> C) { content = c() }
    var body: some View {
        content.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }
}

func actionIcon(_ a: String) -> String {
    switch a {
    case "screenshot": return "camera.viewfinder"
    case "clipboard": return "doc.on.clipboard"
    case "playpause": return "playpause.fill"
    case "next": return "forward.fill"
    case "mute": return "speaker.slash.fill"
    case "mission": return "rectangle.3.group"
    case "sleep": return "moon.fill"
    case "awake": return "cup.and.saucer.fill"
    case "app": return "square.grid.2x2"
    case "volume": return "speaker.wave.2.fill"
    case "bright": return "sun.max.fill"
    case "kbd", "kbdup", "kbddown": return "keyboard"
    case "prev": return "backward.fill"
    case "volup", "voldown": return "speaker.wave.3.fill"
    case "brightup", "brightdown": return "sun.max"
    case "mic": return "mic.slash.fill"
    case "dark": return "circle.lefthalf.filled"
    case "lock": return "lock.fill"
    case "spotlight": return "magnifyingglass"
    case "songswipe": return "arrow.left.arrow.right"
    case "stopmusic": return "playpause.fill"
    case "quitmusic": return "xmark.circle.fill"
    default: return "plus"
    }
}

// Trackpad'in görseli: bölgeye tıkla, noktayı sürükleyip boyutunu ayarla
struct TrackpadEditor: View {
    @ObservedObject var p = prefs
    @State var sel = "bl"
    let W: CGFloat = 330
    let H: CGFloat = 206
    let all = ["left", "right", "top", "bottom", "tl", "tr", "bl", "br"]

    func title(_ z: String) -> String {
        ["tl": T("topLeft"), "tr": T("topRight"), "bl": T("bottomLeft"), "br": T("bottomRight"),
         "left": T("leftEdge"), "right": T("rightEdge"), "top": T("topStrip"), "bottom": T("bottomStrip")][z] ?? z
    }
    func limits(_ z: String) -> (w: ClosedRange<Double>, h: ClosedRange<Double>) {
        switch z {
        case "left", "right": return (0.03...0.3, 0.15...1)
        case "top", "bottom": return (0.2...1, 0.06...0.3)
        default: return (0.08...0.5, 0.08...0.6)
        }
    }
    func rect(_ z: String) -> CGRect {
        let sz = p.size(z)
        let w = sz.w * W, h = sz.h * H
        switch z {
        case "tl": return CGRect(x: 0, y: 0, width: w, height: h)
        case "tr": return CGRect(x: W - w, y: 0, width: w, height: h)
        case "bl": return CGRect(x: 0, y: H - h, width: w, height: h)
        case "br": return CGRect(x: W - w, y: H - h, width: w, height: h)
        case "left": return CGRect(x: 0, y: (H - h) / 2, width: w, height: h)
        case "top": return CGRect(x: (W - w) / 2, y: 0, width: w, height: h)
        case "bottom": return CGRect(x: (W - w) / 2, y: H - h, width: w, height: h)
        default: return CGRect(x: W - w, y: (H - h) / 2, width: w, height: h)
        }
    }
    func handle(_ z: String) -> CGPoint {
        let r = rect(z)
        switch z {
        case "tl", "top": return CGPoint(x: r.maxX, y: r.maxY)
        case "tr": return CGPoint(x: r.minX, y: r.maxY)
        case "bl": return CGPoint(x: r.maxX, y: r.minY)
        case "br": return CGPoint(x: r.minX, y: r.minY)
        case "left", "bottom": return CGPoint(x: r.maxX, y: r.minY)
        default: return CGPoint(x: r.minX, y: r.minY)
        }
    }
    func resize(_ z: String, _ pt: CGPoint) {
        let w: CGFloat
        let h: CGFloat
        switch z {
        case "left": w = pt.x / W; h = 1 - 2 * pt.y / H
        case "right": w = (W - pt.x) / W; h = 1 - 2 * pt.y / H
        case "top": w = 2 * (pt.x / W - 0.5); h = pt.y / H
        case "bottom": w = 2 * (pt.x / W - 0.5); h = (H - pt.y) / H
        case "tl": w = pt.x / W; h = pt.y / H
        case "tr": w = (W - pt.x) / W; h = pt.y / H
        case "bl": w = pt.x / W; h = (H - pt.y) / H
        default: w = (W - pt.x) / W; h = (H - pt.y) / H
        }
        let l = limits(z)
        p.sizes[z] = [min(max(Double(w), l.w.lowerBound), l.w.upperBound),
                      min(max(Double(h), l.h.lowerBound), l.h.upperBound)]
    }
    func bind(_ idx: Int) -> Binding<Double> {
        Binding(get: { let v = p.size(sel); return Double(idx == 0 ? v.w : v.h) },
                set: { n in let v = p.size(sel); p.sizes[sel] = idx == 0 ? [n, Double(v.h)] : [Double(v.w), n] })
    }
    var body: some View {
        let isSwipe = ["left", "right", "top", "bottom"].contains(sel)
        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 22).fill(Color.primary.opacity(0.05))
                    RoundedRectangle(cornerRadius: 22).stroke(Color.primary.opacity(0.2), lineWidth: 1.5)
                    ForEach(all, id: \.self) { z in
                        let r = rect(z)
                        ZStack {
                            RoundedRectangle(cornerRadius: 10).fill(Color.accentColor.opacity(sel == z ? 0.45 : 0.16))
                            RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor.opacity(sel == z ? 1 : 0.45), lineWidth: sel == z ? 2 : 1)
                            Image(systemName: actionIcon(p.act(z))).font(.system(size: 13, weight: .semibold))
                        }
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                        .onTapGesture { sel = z }
                    }
                    Circle().fill(Color.white)
                        .overlay(Circle().stroke(Color.accentColor, lineWidth: 3))
                        .frame(width: 16, height: 16)
                        .position(handle(sel))
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("pad")).onChanged { resize(sel, $0.location) })
                }
                .coordinateSpace(name: "pad")
                .frame(width: W, height: H)
                VStack(alignment: .leading, spacing: 2) {
                    Text(T("keyboard")).font(.system(size: 11, weight: .semibold))
                    HStack(spacing: 8) {
                        Image(systemName: "sun.min").foregroundColor(.secondary)
                        KeyboardSlider()
                        Image(systemName: "sun.max.fill").foregroundColor(.secondary)
                    }
                }.frame(width: W)
                Text(T("editorHint")).font(.system(size: 11)).foregroundColor(.secondary).frame(width: W, alignment: .leading)
                Button(T("reset")) { p.sizes = [:] }.buttonStyle(.link).font(.system(size: 11))
            }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title(sel)).font(.system(size: 15, weight: .bold))
                    if isSwipe {
                        ZonePicker(zone: sel, title: T("swipeAction"))
                        if sel == "top" { ZonePicker(zone: "top_h", title: T("holdPress")) }
                    } else {
                        ZonePicker(zone: sel, title: T("soft"))
                        ZonePicker(zone: sel + "_h", title: T("hard"))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(T("width")).font(.system(size: 10)).foregroundColor(.secondary)
                        Slider(value: bind(0), in: limits(sel).w)
                        Text(T("height")).font(.system(size: 10)).foregroundColor(.secondary)
                        Slider(value: bind(1), in: limits(sel).h)
                    }.frame(width: 140)
                }
            }.frame(width: 172)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var p = prefs
    @State var login = SMAppService.mainApp.status == .enabled
    @State var tab = 0

    func side(_ i: Int, _ icon: String, _ t: String) -> some View {
        Button { tab = i } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 18)
                Text(t)
                Spacer()
            }
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 9).fill(tab == i ? Color.accentColor.opacity(0.28) : Color.clear))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    @ViewBuilder var content: some View {
        switch tab {
        case 0:
            Section { TrackpadEditor().frame(maxWidth: .infinity) }
            Section(T("gestures")) {
                HStack(spacing: 24) {
                    ZonePicker(zone: "three", title: T("threeTap"))
                    ZonePicker(zone: "four", title: T("fourTap"))
                }.frame(maxWidth: .infinity)
            }
        case 1:
            Section {
                Toggle(T("login"), isOn: Binding(get: { login }, set: { v in
                    if v { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                    login = SMAppService.mainApp.status == .enabled
                }))
                Toggle(T("songPeek"), isOn: $p.peek)
            }
            Section(T("sensitivity")) {
                LabeledContent(T("sliderSpeed")) { Slider(value: $p.step, in: 0.02...0.18).frame(width: 180) }
                LabeledContent(T("kbdSens")) { Slider(value: $p.kbdSpeed, in: 0.8...6).frame(width: 180) }
                Stepper("\(T("tapsCount")): \(p.taps)", value: $p.taps, in: 2...4)
                Picker(T("edgeLock"), selection: $p.guardMode) {
                    Text(T("guard0")).tag(0); Text(T("guard1")).tag(1); Text(T("guard2")).tag(2)
                }
            }
            Section(T("openPerms")) {
                Button("Screen Recording") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
                Button("Accessibility") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!) }
            }
        case 2:
            Picker(T("language"), selection: $p.lang) {
                Text(T("langAuto")).tag("auto")
                ForEach(langs) { Text($0.name).tag($0.id) }
            }.pickerStyle(.inline)
        default:
            Section {
                VStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                    Text("VTools").font(.system(size: 22, weight: .bold))
                    Text("Developer: Vefa Çiftçi")
                    Link("github.com/QUQAAS", destination: URL(string: "https://github.com/QUQAAS/")!)
                    if let r = Bundle.main.object(forInfoDictionaryKey: "RepoURL") as? String, let u = URL(string: r) {
                        Link("GitHub Repository", destination: u)
                    }
                }.frame(maxWidth: .infinity)
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(nsImage: logo(24))
                    Text("VTools").font(.system(size: 18, weight: .bold))
                }.padding(.bottom, 14).padding(.leading, 6)
                side(0, "hand.point.up.left.fill", T("trackpad"))
                side(1, "gearshape", T("general"))
                side(2, "globe", T("language"))
                side(3, "info.circle", T("about"))
                Spacer()
            }
            .padding(14).frame(width: 190)
            .background(Color.primary.opacity(0.04))
            Form { content }.formStyle(.grouped)
        }
        .frame(width: 820, height: 580)
        .fontDesign(.rounded)
    }
}

var settingsWindow: NSWindow?
final class MenuActions: NSObject {
    @objc func openSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            w.title = "VTools " + T("settings")
            w.isReleasedWhenClosed = false
            w.titlebarAppearsTransparent = true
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
          let c = dlsym(lib, "MTDeviceStart") else { model.show(T("noTrackpad")); return }
    let list = unsafeBitCast(a, to: CreateList.self)().takeRetainedValue()
    devices = list
    for i in 0..<CFArrayGetCount(list) {
        let dev = UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(list, i)!)
        unsafeBitCast(b, to: Register.self)(dev, onFrame)
        unsafeBitCast(c, to: Start.self)(dev, 0)
    }
}

func restartTrackpad() {
    guard let lib = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
          let u = dlsym(lib, "MTUnregisterContactFrameCallback"), let x = dlsym(lib, "MTDeviceStop"),
          let list = devices else { return }
    typealias Stop = @convention(c) (UnsafeMutableRawPointer) -> Void
    for i in 0..<CFArrayGetCount(list) {
        let dev = UnsafeMutableRawPointer(mutating: CFArrayGetValueAtIndex(list, i)!)
        unsafeBitCast(u, to: Register.self)(dev, onFrame)
        unsafeBitCast(x, to: Stop.self)(dev)
    }
    fingers = []
    startTrackpad()
}

let onClick: CGEventTapCallBack = { _, type, event, _ in
    let pass = Unmanaged.passUnretained(event)
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let t = tapPort { CGEvent.tapEnable(tap: t, enable: true) }
        return pass
    }
    if type == .leftMouseDown && !typingBlocked && fingers.count == 3 {
        let a = prefs.zones["three"] ?? "none"
        if a == "middle" { middleDown = true }
        else if a != "none" { swallowUp = true; DispatchQueue.main.async { run("three") }; return nil }
    }
    if type == .leftMouseDown && !typingBlocked && fingers.count == 1, let z = cornerZone(fingers[0]),
       prefs.act(z + "_h") != "none" {
        swallowUp = true
        DispatchQueue.main.async { run(z + "_h") }
        return nil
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
    guard let t = tapPort else { model.show(T("accPerm")); return }
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
}

struct Ev: Identifiable {
    let id = UUID()
    let date: Date
    let allDay: Bool
    let title: String
    let color: Color
}
final class Live: ObservableObject {
    @Published var title: String? = nil
    @Published var artist = ""
    @Published var player: String? = nil
    @Published var playing = false
    @Published var position = 0.0
    var positionDate = Date()
    @Published var duration = 1.0
    @Published var events: [Ev] = []
    @Published var day = Calendar.current.startOfDay(for: Date())
    @Published var charging = false
    @Published var cover: NSImage? = nil { didSet { tint = coverColor(cover) } }
    @Published var tint = Color.gray
    @Published var timerEnd: Date? = nil
    @Published var battery = 0
    @Published var ram = 0
}
let live = Live()
var trackKey = ""

var scripts: [String: NSAppleScript] = [:]
func script(_ src: String) -> NSAppleEventDescriptor? {
    guard let s = scripts[src] ?? NSAppleScript(source: src) else { return nil }
    if scripts.count < 40 { scripts[src] = s }
    var err: NSDictionary?
    let r = s.executeAndReturnError(&err)
    return err == nil ? r : nil
}

// Spotify, Müzik ve tarayıcıdaki YouTube / YouTube Music okunur
let browsers = [("com.apple.Safari", "Safari"), ("com.google.Chrome", "Google Chrome"),
                ("com.brave.Browser", "Brave Browser"), ("com.microsoft.edgemac", "Microsoft Edge")]
var videoID = ""

func isBrowser(_ name: String) -> Bool { browsers.contains { $0.1 == name } }

// JavaScript'i AppleScript metninin içine güvenle koyar
func quoted(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

func runJS(_ browser: String, _ js: String) -> String {
    browser == "Safari" ? "do JavaScript \(quoted(js)) in t" : "execute t javascript \(quoted(js))"
}

// Sonuç: başlık, kanal, konum, süre, video kimliği, çalıyor mu
let youtubeInfoJS = #"""
(function(){
var v=document.querySelector('video.html5-main-video');
var music=location.hostname==='music.youtube.com';
if(!v||!isFinite(v.duration)||!(music||location.pathname==='/watch'||location.pathname.indexOf('/shorts/')===0))return '';
var m=navigator.mediaSession&&navigator.mediaSession.metadata;
var o=document.querySelector('ytd-watch-metadata #owner ytd-channel-name a');
var id=new URLSearchParams(location.search).get('v')||location.pathname.split('/').pop();
var title=(m&&m.title)||document.title.replace(/^\(\d+\) /,'').replace(/ - YouTube$/,'');
var artist=(m&&m.artist)||(o?o.textContent.trim():'YouTube');
return [title,artist,Math.floor(v.currentTime),Math.floor(v.duration),id,!v.paused&&!v.ended].join(String.fromCharCode(10));
})()
"""#

// Çalan sekme varsa onu, yoksa en son izlenen videoyu verir
func youtubeInfo(_ browser: String) -> [String]? {
    guard let r = script("""
        tell application "\(browser)"
            set best to ""
            repeat with w in windows
                try
                repeat with t in tabs of w
                    try
                        if (URL of t) contains "youtube.com" then
                            set r to \(runJS(browser, youtubeInfoJS))
                            if r ends with "true" then return r
                            if r is not "" and (best is "" or r contains \(quoted(videoID.isEmpty ? "-yok-" : videoID))) then set best to r
                        end if
                    end try
                end repeat
                end try
            end repeat
            return best
        end tell
        """)?.stringValue else { return nil }
    let a = r.components(separatedBy: "\n")
    return a.count == 6 ? a : nil
}

// Yalnızca gösterilen videonun sekmesinde komut çalıştırır
func youtubeDo(_ browser: String, _ action: String) {
    let js: String = "(function(){var v=document.querySelector('video.html5-main-video');"
        + "var id=new URLSearchParams(location.search).get('v')||location.pathname.split('/').pop();"
        + "if(!v||id!=='\(videoID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })')return '';"
        + action + ";return 'ok';})()"
    _ = script("""
        tell application "\(browser)"
            repeat with w in windows
                try
                repeat with t in tabs of w
                    try
                        if (URL of t) contains "youtube.com" then
                            if (\(runJS(browser, js))) is "ok" then return
                        end if
                    end try
                end repeat
                end try
            end repeat
        end tell
        """)
}

func updateSong() {
    let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
    var found: [(name: String, a: [String])] = []   // başlık, sanatçı, konum, süre, kimlik, çalıyor
    for (id, name) in [("com.spotify.client", "Spotify"), ("com.apple.Music", "Music")] where running.contains(id) {
        guard let r = script("""
            tell application "\(name)"
                if player state is stopped then return ""
                return (name of current track) & linefeed & (artist of current track) & linefeed & ((player position) as integer) & linefeed & ((duration of current track) as integer) & linefeed & "-" & linefeed & ((player state is playing) as text)
            end tell
            """)?.stringValue, !r.isEmpty else { continue }
        let a = r.components(separatedBy: "\n")
        if a.count == 6 { found.append((name, a)) }
    }
    for (id, name) in browsers where running.contains(id) {
        if let a = youtubeInfo(name) { found.append((name, a)) }
    }
    // önce çalan; hiçbiri çalmıyorsa en son gösterilen
    guard let pick = found.first(where: { $0.a[5] == "true" }) ?? found.first(where: { $0.name == live.player }) ?? found.first else {
        live.title = nil; live.cover = nil; live.player = nil; live.playing = false; trackKey = ""; videoID = ""
        return
    }
    let name = pick.name, a = pick.a
    live.player = name; live.title = a[0]; live.artist = a[1]
    live.position = Double(a[2]) ?? 0
    live.positionDate = Date()
    live.duration = max((Double(a[3]) ?? 1) / (name == "Spotify" ? 1000 : 1), 1)
    live.playing = a[5] == "true"
    videoID = isBrowser(name) ? a[4] : ""
    let key = a[0] + a[1]
    guard key != trackKey else { return }
    trackKey = key
    live.cover = nil
    if prefs.peek && live.playing { model.showPeek(a[1].isEmpty ? a[0] : a[0] + "  •  " + a[1]) }
    if name == "Music" {
        if let d = script("tell application \"Music\" to get raw data of artwork 1 of current track")?.data {
            live.cover = NSImage(data: d)
        }
        return
    }
    let art = isBrowser(name) ? "https://i.ytimg.com/vi/\(a[4])/mqdefault.jpg"
        : script("tell application \"Spotify\" to get artwork url of current track")?.stringValue
    if let u = art, let url = URL(string: u) {
        URLSession.shared.dataTask(with: url) { d, _, _ in
            DispatchQueue.main.async { if trackKey == key, let d = d { live.cover = NSImage(data: d) } }
        }.resume()
    }
}

func control(_ cmd: String, _ key: Int? = nil) {
    var done = false
    if let p = live.player, isBrowser(p) {
        switch cmd {
        case "playpause": youtubeDo(p, "v.paused?v.play():v.pause()")
        case "next track": youtubeDo(p, "var b=document.querySelector('ytmusic-player-bar .next-button, .ytp-next-button');if(b)b.click()")
        case "previous track": youtubeDo(p, "var b=document.querySelector('ytmusic-player-bar .previous-button');if(b){b.click()}else if(v.currentTime>3||!history.length){v.currentTime=0}else{var q=document.querySelector('.ytp-prev-button');if(q&&q.offsetParent){q.click()}else{v.currentTime=0}}")
        default:
            if let t = Int(cmd.replacingOccurrences(of: "set player position to ", with: "")) { youtubeDo(p, "v.currentTime=\(t)") }
        }
        done = true
    } else if let p = live.player {
        // Spotify "önceki"de şarkıyı başa sarıyor; önce başa al ki gerçekten öncekine geçsin
        if p == "Spotify" && cmd == "previous track" { _ = script("tell application \"Spotify\" to set player position to 0") }
        done = script("tell application \"\(p)\" to \(cmd)") != nil
    }
    if !done, let k = key { mediaKey(k) }
    updateSong()
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { updateSong() }
}

let store = EKEventStore()
func updateCalendar() {
    let today = Calendar.current.isDateInToday(live.day)
    let from = today ? Date() : live.day
    let to = live.day.addingTimeInterval(today ? 172800 : 86400)
    let list = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
    live.events = list.sorted { $0.startDate < $1.startDate }.prefix(3).map { e in
        Ev(date: e.startDate, allDay: e.isAllDay, title: e.title ?? "", color: Color(nsColor: e.calendar.color))
    }
}
func select(_ d: Date) { live.day = Calendar.current.startOfDay(for: d); updateCalendar() }

func updateStats() {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    for src in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
        if let d = IOPSGetPowerSourceDescription(info, src)?.takeUnretainedValue() as? [String: Any],
           let c = d[kIOPSCurrentCapacityKey] as? Int {
            if live.battery != c { live.battery = c }
            let ac = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            if live.charging != ac { live.charging = ac }
        }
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
        let r = Int(pages * UInt64(getpagesize()) * 100 / ProcessInfo.processInfo.physicalMemory)
        if live.ram != r { live.ram = r }
    }
    if let e = live.timerEnd, e <= Date() {
        live.timerEnd = nil
        NSSound(named: "Glass")?.play()
        model.show(T("timeUp"))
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

struct Wave: NSViewRepresentable {
    let color: Color
    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: CGRect(x: 0, y: 0, width: 22, height: 14))
        v.wantsLayer = true
        // her barın kendi ritmi: yükseklikler (pt), ilk ve son değer aynı
        let heights: [[CGFloat]] = [
            [4, 8, 5, 10, 6, 4], [7, 12, 6, 9, 13, 7], [10, 6, 14, 8, 11, 10],
            [8, 13, 7, 12, 5, 8], [6, 9, 12, 5, 10, 6], [4, 7, 4, 9, 5, 4]]
        let times: [Double] = [1.5, 1.3, 1.2, 1.4, 1.25, 1.6]
        for i in 0..<6 {
            let bar = CALayer()
            bar.frame = CGRect(x: CGFloat(i) * 4, y: 5, width: 2, height: 4)
            bar.cornerRadius = 1
            let a = CAKeyframeAnimation(keyPath: "bounds.size.height")
            a.values = heights[i]; a.duration = times[i]; a.calculationMode = .cubic
            a.repeatCount = .infinity; a.isRemovedOnCompletion = false
            bar.add(a, forKey: "wave")
            v.layer?.addSublayer(bar)
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        v.layer?.sublayers?.forEach { $0.backgroundColor = NSColor(color).cgColor }
    }
}

// üst köşeleri ekrana kavisle bağlanan çentik
struct NotchShape: Shape {
    var radius: CGFloat
    var animatableData: CGFloat { get { radius } set { radius = newValue } }
    func path(in r: CGRect) -> Path {
        let t: CGFloat = 8
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addQuadCurve(to: CGPoint(x: r.minX + t, y: r.minY + t), control: CGPoint(x: r.minX + t, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.maxY - radius))
        p.addQuadCurve(to: CGPoint(x: r.minX + t + radius, y: r.maxY), control: CGPoint(x: r.minX + t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t - radius, y: r.maxY))
        p.addQuadCurve(to: CGPoint(x: r.maxX - t, y: r.maxY - radius), control: CGPoint(x: r.maxX - t, y: r.maxY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY + t))
        p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.maxX - t, y: r.minY))
        p.closeSubpath()
        return p
    }
}

func fmtTime(_ s: Double) -> String {
    let t = Int(max(s, 0))
    return String(format: "%d:%02d", t / 60, t % 60)
}

func seek(to t: Double) {
    live.position = t
    live.positionDate = Date()
    control("set player position to \(Int(t))")
}

func seek(by d: Double) {
    let now = live.position + (live.playing ? Date().timeIntervalSince(live.positionDate) : 0)
    seek(to: min(max(now + d, 0), live.duration))
}

func fmtDate(_ d: Date, pattern: String? = nil, date: DateFormatter.Style = .none, time: DateFormatter.Style = .none, rel: Bool = false) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: prefs.code)
    if let p = pattern { f.dateFormat = p }
    else { f.dateStyle = date; f.timeStyle = time; f.doesRelativeDateFormatting = rel }
    return f.string(from: d)
}

func weekdaySymbols() -> [String] {
    let f = DateFormatter()
    f.locale = Locale(identifier: prefs.code)
    let s = f.veryShortStandaloneWeekdaySymbols ?? ["S", "M", "T", "W", "T", "F", "S"]
    let first = Calendar.current.firstWeekday - 1
    return (0..<7).map { s[(first + $0) % 7] }
}

struct Cover: View {
    @ObservedObject var l = live
    var body: some View {
        Group {
            if let c = l.cover { Image(nsImage: c).resizable().scaledToFill() }
            else { Image(systemName: "music.note").foregroundColor(.gray) }
        }
    }
}

// İnce ilerleme çubuğu: solda geçen, sağda kalan süre
struct ProgressBar: View {
    @ObservedObject var l = live
    @State var drag: Double? = nil
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let cur = l.position + (l.playing ? ctx.date.timeIntervalSince(l.positionDate) : 0)
            let pos = drag ?? min(max(cur, 0), l.duration)
            HStack(spacing: 6) {
                Text(fmtTime(pos)).frame(width: 36, alignment: .leading)
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2)).frame(height: 4)
                        Capsule().fill(Color.white).frame(width: g.size.width * CGFloat(pos / max(l.duration, 1)), height: 4)
                    }
                    .frame(width: g.size.width, height: g.size.height, alignment: .leading)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { drag = Double(min(max($0.location.x / g.size.width, 0), 1)) * l.duration }
                        .onEnded { v in
                            let t = Double(min(max(v.location.x / g.size.width, 0), 1)) * l.duration
                            drag = nil
                            seek(to: t)
                        })
                }.frame(height: 12)
                Text("-" + fmtTime(l.duration - pos)).frame(width: 40, alignment: .trailing)
            }
            .font(.system(size: 10).monospacedDigit()).foregroundColor(.gray)
        }
    }
}

struct MonthGrid: View {
    @ObservedObject var p = prefs
    @ObservedObject var l = live
    func move(_ n: Int) { if let d = Calendar.current.date(byAdding: .month, value: n, to: l.day) { select(d) } }
    var body: some View {
        let cal = Calendar.current
        let start = cal.date(from: cal.dateComponents([.year, .month], from: l.day)) ?? l.day
        let n = cal.range(of: .day, in: .month, for: start)?.count ?? 30
        let lead = (cal.component(.weekday, from: start) - cal.firstWeekday + 7) % 7
        let cells: [Int] = Array(repeating: 0, count: lead) + Array(1...n)
        let wd = weekdaySymbols()
        VStack(spacing: 3) {
            HStack {
                Text(fmtDate(start, pattern: "LLLL yyyy").capitalized).font(.system(size: 11, weight: .semibold))
                Spacer()
                Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 22, height: 14).contentShape(Rectangle()) }
                Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 22, height: 14).contentShape(Rectangle()) }
            }.font(.system(size: 9, weight: .bold)).buttonStyle(.plain)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(20), spacing: 0), count: 7), spacing: 1) {
                ForEach(0..<7, id: \.self) { Text(wd[$0]).font(.system(size: 8)).foregroundColor(.gray) }
                ForEach(0..<cells.count, id: \.self) { i in
                    let d = cells[i]
                    if d == 0 { Color.clear.frame(width: 18, height: 16) } else {
                        let date = cal.date(byAdding: .day, value: d - 1, to: start) ?? start
                        Button { select(date) } label: {
                            Text("\(d)").font(.system(size: 10, weight: cal.isDateInToday(date) ? .bold : .regular))
                                .frame(width: 18, height: 16)
                                .background(Circle().fill(cal.isDateInToday(date) ? Color.red : (cal.isDate(date, inSameDayAs: l.day) ? Color.white.opacity(0.28) : .clear)))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }.frame(width: 140)
    }
}

struct CalendarCard: View {
    @ObservedObject var l = live
    @ObservedObject var p = prefs
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(fmtDate(l.day, pattern: "EEEE").uppercased()).font(.system(size: 9, weight: .bold)).foregroundColor(.red)
                HStack {
                    Text("\(Calendar.current.component(.day, from: l.day))").font(.system(size: 24, weight: .light))
                    Spacer()
                    Button { model.hover = false; openAddEvent() } label: { Image(systemName: "plus.circle.fill").font(.system(size: 18)) }
                        .buttonStyle(.plain).help(T("addEvent"))
                }
                if l.events.isEmpty { Text(T("noEvents")).font(.system(size: 10)).foregroundColor(.gray) }
                ForEach(l.events) { e in
                    HStack(spacing: 5) {
                        Capsule().fill(e.color).frame(width: 3, height: 20)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(e.title).font(.system(size: 10, weight: .medium)).lineLimit(1)
                            Text(e.allDay ? T("allDay") : fmtDate(e.date, time: .short)).font(.system(size: 9)).foregroundColor(.gray)
                        }
                    }
                }
            }.frame(width: 92, alignment: .leading)
            MonthGrid()
        }
    }
}

struct AddEvent: View {
    @State var title = ""
    @State var date: Date
    @State var allDay = false
    @State var error = ""
    func save() {
        let e = EKEvent(eventStore: store)
        e.title = title; e.isAllDay = allDay; e.startDate = date; e.endDate = date.addingTimeInterval(3600)
        e.calendar = store.defaultCalendarForNewEvents
        do { try store.save(e, span: .thisEvent); select(date); eventWindow?.close() }
        catch { self.error = error.localizedDescription }
    }
    var body: some View {
        Form {
            TextField(T("eventTitle"), text: $title)
            DatePicker(T("date"), selection: $date, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
            Toggle(T("allDay").capitalized, isOn: $allDay)
            if !error.isEmpty { Text(error).foregroundColor(.red) }
            HStack {
                Spacer()
                Button(T("cancel")) { eventWindow?.close() }.keyboardShortcut(.cancelAction)
                Button(T("save"), action: save).keyboardShortcut(.defaultAction).disabled(title.isEmpty)
            }
        }.formStyle(.grouped).frame(width: 340, height: 230)
    }
}
var eventWindow: NSWindow?
func openAddEvent() {
    let cal = Calendar.current
    let hour = min(cal.component(.hour, from: Date()) + 1, 23)
    let date = cal.date(bySettingHour: hour, minute: 0, second: 0, of: live.day) ?? live.day
    eventWindow?.close()
    let w = NSWindow(contentViewController: NSHostingController(rootView: AddEvent(date: date)))
    w.title = T("addEvent"); w.styleMask = [.titled, .closable]; w.isReleasedWhenClosed = false
    eventWindow = w
    NSApp.activate(ignoringOtherApps: true); w.center(); w.makeKeyAndOrderFront(nil)
}

struct BatteryIcon: View {
    let level: Int
    let charging: Bool
    var color: Color { charging ? .green : (level <= 20 ? .red : (ProcessInfo.processInfo.isLowPowerModeEnabled ? .yellow : .white)) }
    var body: some View {
        HStack(spacing: 4) {
            Text("%\(level)").font(.system(size: 11, weight: .medium).monospacedDigit())
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3.5).stroke(Color.white.opacity(0.45), lineWidth: 1)
                    RoundedRectangle(cornerRadius: 2).fill(color).frame(width: max(2, 19 * CGFloat(level) / 100), height: 8).padding(.leading, 2)
                    if charging { Image(systemName: "bolt.fill").font(.system(size: 9)).shadow(color: .black, radius: 1).frame(width: 23) }
                }.frame(width: 23, height: 12)
                Capsule().fill(Color.white.opacity(0.45)).frame(width: 1.5, height: 4)
            }
        }
    }
}

// Yazı sağdan girip soldan çıkar
struct Marquee: View {
    static let width: CGFloat = 270
    static let speed: CGFloat = 70
    static func textWidth(_ t: String) -> CGFloat {
        ceil((t as NSString).size(withAttributes: [.font: roundedFont(12)]).width)
    }
    static func duration(_ t: String) -> Double { Double((width + textWidth(t)) / speed) }
    let text: String
    @State var x = Marquee.width
    var body: some View {
        Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1).fixedSize()
            .offset(x: x)
            .frame(width: Marquee.width, height: 16, alignment: .leading)
            .clipped()
            .onAppear {
                DispatchQueue.main.async {
                    withAnimation(.linear(duration: Marquee.duration(text))) { x = -Marquee.textWidth(text) }
                }
            }
    }
}

struct Island: View {
    @ObservedObject var m = model
    @ObservedObject var l = live
    @ObservedObject var p = prefs
    let notchW: CGFloat
    let notchH: CGFloat
    func left(_ e: Date) -> some View {
        Text(timerInterval: Date()...max(e, Date()), countsDown: true).monospacedDigit()
    }
    func chip(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) {
            Text(t).font(.system(size: 11, weight: .medium)).lineLimit(1).fixedSize()
                .padding(.horizontal, 9).padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.14)))
        }.buttonStyle(.plain)
    }
    var music: some View {
        HStack(spacing: 12) {
            Cover().frame(width: 92, height: 92).background(Color.white.opacity(0.1))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.title ?? T("noMusic")).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        if l.title != nil { Text(l.artist).font(.system(size: 11)).foregroundColor(.gray).lineLimit(1) }
                    }
                    Spacer(minLength: 0)
                    if l.playing { Wave(color: l.tint).frame(width: 22, height: 14) }
                }
                if l.title != nil { ProgressBar() }
                HStack(spacing: 14) {
                    Button { control("previous track", 18) } label: { Image(systemName: "backward.fill") }
                    Button { seek(by: -10) } label: { Image(systemName: "gobackward.10") }
                    Button { control("playpause", 16) } label: { Image(systemName: l.playing ? "pause.fill" : "play.fill").font(.system(size: 20)).frame(width: 22) }
                    Button { seek(by: 10) } label: { Image(systemName: "goforward.10") }
                    Button { control("next track", 17) } label: { Image(systemName: "forward.fill") }
                }.font(.system(size: 13)).buttonStyle(.plain).frame(maxWidth: .infinity)
            }
        }
    }
    var header: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                if let e = l.timerEnd {
                    left(e).font(.system(size: 12, weight: .medium)).frame(width: 48, alignment: .leading)
                    chip(T("cancel")) { l.timerEnd = nil }
                } else {
                    Image(systemName: "timer").foregroundColor(.gray)
                    ForEach([1, 5, 25], id: \.self) { n in
                        chip("\(n)\(T("min"))") { l.timerEnd = Date().addingTimeInterval(Double(n * 60)) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: notchW, height: 1)
            HStack(spacing: 10) {
                BatteryIcon(level: l.battery, charging: l.charging)
                Button { m.hover = false; menuActions.openSettings() } label: {
                    Image(systemName: "gearshape.fill").font(.system(size: 13)).contentShape(Rectangle())
                }.buttonStyle(.plain).help(T("settings"))
            }.frame(maxWidth: .infinity, alignment: .trailing)
        }.padding(.horizontal, 12)
    }
    var body: some View {
        let open = m.hover || m.message != nil
        let active = l.playing || l.timerEnd != nil
        let peeking = !open && m.peek != nil
        let idle: CGFloat = active ? notchW + (l.timerEnd != nil ? 96 : 66) : notchW
        let w: CGFloat = m.message != nil ? 360 : (m.hover ? 570 : (peeking ? max(idle, Marquee.width + 30) : idle))
        VStack(spacing: peeking ? 2 : 8) {
            HStack {
                if !open && active {
                    if l.playing { Cover().frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 5)) }
                    Spacer()
                    if let e = l.timerEnd { left(e).font(.system(size: 11)).frame(width: 40) }
                    else { Wave(color: l.tint).frame(width: 22, height: 14) }
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .frame(height: notchH)
            .overlay { if m.hover && m.message == nil { header } }
            if peeking, let t = m.peek {
                Marquee(text: t).id(t)
            }
            if let msg = m.message {
                Text(msg).font(.system(size: 13, weight: .medium))
            } else if m.hover {
                HStack(alignment: .center, spacing: 10) {
                    music.frame(width: 264)
                    Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 110)
                    CalendarCard()
                }.padding(.horizontal, 16)
            }
        }
        .foregroundColor(.white)
        .fontDesign(.rounded)
        .padding(.bottom, open ? 10 : (peeking ? 7 : 0))
        .frame(width: w)
        .padding(.horizontal, 8)
        .background(Color.black)
        .clipShape(NotchShape(radius: open ? 26 : 12))
        .background(GeometryReader { g in
            Color.clear
                .onAppear { model.islandSize = g.size }
                .onChange(of: g.size) { model.islandSize = $0 }
        })
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: w)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: peeking)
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
let size = CGSize(width: 680, height: 290)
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
func roundedFont(_ size: CGFloat, _ w: NSFont.Weight = .medium) -> NSFont {
    let f = NSFont.systemFont(ofSize: size, weight: w)
    if let d = f.fontDescriptor.withDesign(.rounded), let r = NSFont(descriptor: d, size: size) { return r }
    return f
}
func menuItem(_ title: String, _ icon: String, _ sel: Selector, _ key: String) -> NSMenuItem {
    let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
    it.attributedTitle = NSAttributedString(string: title, attributes: [.font: roundedFont(13)])
    it.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
    return it
}
func buildMenu() {
    let m = NSMenu()
    let gear = menuItem(T("settings") + "…", "gearshape.fill", #selector(MenuActions.openSettings), ",")
    gear.target = menuActions
    m.addItem(gear)
    m.addItem(.separator())
    m.addItem(menuItem(T("quit"), "power", #selector(NSApplication.terminate(_:)), "q"))
    item.menu = m
}
buildMenu()
var langSink = Set<AnyCancellable>()
prefs.$lang.dropFirst().sink { _ in
    DispatchQueue.main.async {
        buildMenu()
        settingsWindow?.title = "VTools " + T("settings")
    }
}.store(in: &langSink)

_ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
startTrackpad()
startClicks()
Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { _ in checkPasteboard() }.tolerance = 0.3
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
    updateStats()
    // izin sonradan verilirse yeniden başlatmaya gerek kalmasın
    if tapPort == nil && AXIsProcessTrusted() { startClicks() }
}.tolerance = 0.2
Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in updateSong() }.tolerance = 0.5
// şarkı değişimini yoklamak yerine uygulamadan haber al
for n in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
    DistributedNotificationCenter.default().addObserver(forName: Notification.Name(n), object: nil, queue: .main) { _ in updateSong() }
}
NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { _ in updateCalendar() }
// uykudan dönünce trackpad ve tık dinleyicisi takılmasın
NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
        restartTrackpad()
        if let t = tapPort { CGEvent.tapEnable(tap: t, enable: true) }
    }
}
// ekran takılıp çıkınca çentik yerinde kalsın
NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
    guard let sc = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first else { return }
    panel.setFrameOrigin(CGPoint(x: sc.frame.midX - size.width / 2, y: sc.frame.maxY - size.height))
}
// Çentik yalnızca imleç gerçekten üstünde kısa süre durunca açılır, ayrılınca kapanır
var hoverSince: Date? = nil
let hoverTimer = Timer(timeInterval: 0.05, repeats: true) { _ in
    let s = model.islandSize
    let w = max(s.width - 16, 0)   // yanlardaki 8'er puntoluk kavis hariç
    let area = CGRect(x: panel.frame.midX - w / 2, y: panel.frame.maxY - s.height, width: w, height: s.height + 2)
    let inside = area.contains(NSEvent.mouseLocation)
    // durum zaten doğruysa ya da fare tuşu basılıysa (sürükleme) dokunma
    if inside == model.hover || NSEvent.pressedMouseButtons != 0 { hoverSince = nil; return }
    guard let t = hoverSince else { hoverSince = Date(); return }
    if Date().timeIntervalSince(t) < (inside ? 0.2 : 0.15) { return }
    hoverSince = nil
    if inside { select(Date()) }
    model.hover = inside
}
RunLoop.main.add(hoverTimer, forMode: .common)
store.requestFullAccessToEvents { ok, _ in DispatchQueue.main.async { if ok { updateCalendar() } } }
Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in updateCalendar() }
app.run()
