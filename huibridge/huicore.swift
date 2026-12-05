// huicore (мост v2) — логика моста HUI между Pro Tools и iCON P1-Nano (DAW 2 = «iCON P1-Nano Порт 2»).
// Порт для Pro Tools держит huibridge (huiport.swift) и запускает этот процесс; связь через «P1 HUI Link PT/Core».
//
//  1. Ping: прошивка P1-Nano в HUI не отвечает на ping Pro Tools (90 00 00 → 90 00 7F) — отвечает мост.
//  2. Следование за выделением: помощник ptslwatch.py (PTSL, Pro Tools Scripting Library) сообщает,
//     какая дорожка выделена в сессии. Мост сдвигает банк HUI так, чтобы выделенная дорожка оказалась
//     на канале 1 (фейдер + ноб 1), а следующие 7 — на остальных нобах. Работает по всей сессии,
//     не только внутри текущих 8. Проверка — по лампе Select канала 1; при расхождении банк
//     выставляется заново от начала.
//  3. Панорама стерео, 3 режима (HUI сам крутит только одну сторону; кнопка Pan переключает все ноби на R):
//       balance — ноб двигает L и R вместе (как в Ableton)         [по умолчанию]
//       width   — по часовой шире, против — к моно
//       lr      — ноб крутит одну сторону; нажатие ноба / кнопка Pan переключает L/R
//     Моно/стерео — из PTSL (без PTSL — разовой проверкой стороны R при смене банка).
//     Нажатие ноба в balance/width — сброс: стерео L/R в края, моно — ровно центр (Default + V-Sel).
//     Быстрые повороты склеиваются в одну пачку (не перегружаем Pro Tools переключениями сторон).
//  4. Кнопки моста (экран User 2 = кнопка «5», ячейки 173–176): CC 112–115 на 16-м канале —
//     112 Bal, 113 Wide, 114 L/R, 115 сторона L<>R.
//
// Pro Tools: Setup → MIDI → MIDI Input Devices — «P1 HUI Bridge» включён;
//            Setup → Peripherals → MIDI Controllers: HUI, Receive From / Send To = «P1 HUI Bridge».
//   huibridge [-v]     (-v — печатать весь трафик)
import CoreMIDI
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let verbose = CommandLine.arguments.contains("-v")
// Слот DAW на контроллере = номер MIDI-порта iCON («iCON P1-Nano Порт 2» / «… Port 2» — язык macOS не важен).
// По умолчанию 2; другой слот: huibridge --daw 1 (или 3).
let DAW: Int = {
    let a = CommandLine.arguments
    if let i = a.firstIndex(of: "--daw"), i + 1 < a.count, let n = Int(a[i + 1]), (1...3).contains(n) { return n }
    return 2
}()
func iconPort(_ name: String) -> Int? {                       // «iCON P1-Nano Порт 2» → 2
    guard name.hasPrefix("iCON P1-Nano") else { return nil }
    return Int(name.split(separator: " ").last ?? "")
}
let ICON = "iCON P1-Nano, порт \(DAW)"
let VNAME = "P1 HUI Bridge"
let HERE = (CommandLine.arguments[0] as NSString).deletingLastPathComponent

func ts() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f.string(from: Date()) }
func log(_ s: String) { print("\(ts()) \(s)") }
func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }
func epName(_ r: MIDIEndpointRef) -> String {
    var cf: Unmanaged<CFString>?; MIDIObjectGetStringProperty(r, kMIDIPropertyDisplayName, &cf)
    return (cf?.takeRetainedValue() as String?) ?? "?"
}
func after(_ s: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f) }

// ---------- лог входящих сообщений контроллера (для разбора «странностей»; ротация по размеру) ----------
let iconLogPath = HERE + "/huibridge-icon.log"
var iconLog: FileHandle? = {
    if !FileManager.default.fileExists(atPath: iconLogPath) { FileManager.default.createFile(atPath: iconLogPath, contents: nil) }
    let h = FileHandle(forWritingAtPath: iconLogPath); h?.seekToEndOfFile(); return h
}()
func logIcon(_ s: String) {
    guard let h = iconLog else { return }
    h.write("\(ts()) \(s)\n".data(using: .utf8)!)
    if h.offsetInFile > 2_000_000 {                        // > 2 МБ — начать заново, старое в .1
        h.closeFile()
        try? FileManager.default.removeItem(atPath: iconLogPath + ".1")
        try? FileManager.default.moveItem(atPath: iconLogPath, toPath: iconLogPath + ".1")
        FileManager.default.createFile(atPath: iconLogPath, contents: nil)
        iconLog = FileHandle(forWritingAtPath: iconLogPath)
    }
}

// ---------- разбор MIDI-потока (running status, sysex) ----------
final class Parser {
    var status: UInt8 = 0, data: [UInt8] = [], sysex: [UInt8]? = nil
    func feed(_ bytes: [UInt8], _ out: ([UInt8]) -> Void) {
        for b in bytes {
            if b >= 0xF8 { out([b]); continue }
            if b == 0xF0 { sysex = [b]; continue }
            if b == 0xF7 { if var s = sysex { s.append(b); out(s) }; sysex = nil; continue }
            if sysex != nil { sysex!.append(b); continue }
            if b & 0x80 != 0 { status = b; data = []; continue }
            guard status != 0 else { continue }
            data.append(b)
            let need = (status & 0xF0 == 0xC0 || status & 0xF0 == 0xD0) ? 1 : 2
            if data.count == need { out([status] + data); data = [] }
        }
    }
}

// ---------- MIDI ----------
var client = MIDIClientRef()
var iconSrc: MIDIEndpointRef = 0, iconDst: MIDIEndpointRef = 0
var vSrc = MIDIEndpointRef(), vDst = MIDIEndpointRef(), vMon = MIDIEndpointRef(), vTest = MIDIEndpointRef()
var inPort = MIDIPortRef(), outPort = MIDIPortRef()
let ptParser = Parser(), iconParser = Parser(), testParser = Parser()

func packet(_ msgs: [[UInt8]], _ send: (UnsafePointer<MIDIPacketList>) -> Void) {
    let bytes = msgs.flatMap { $0 }
    guard !bytes.isEmpty else { return }
    let size = 1024 + bytes.count
    let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8); defer { raw.deallocate() }
    let list = raw.assumingMemoryBound(to: MIDIPacketList.self)
    let pk = MIDIPacketListInit(list)
    MIDIPacketListAdd(list, size, pk, 0, bytes.count, bytes)
    send(list)
}
func toIcon(_ msgs: [[UInt8]]) {
    if vMon != 0 { packet(msgs) { MIDIReceived(vMon, $0) } }       // зеркало для тестов
    guard iconDst != 0 else { return }
    if verbose { log("->ICON \(hex(msgs.flatMap { $0 }))") }
    packet(msgs) { MIDISend(outPort, iconDst, $0) }
}
var linkPTSrc: MIDIEndpointRef = 0, linkCoreDst: MIDIEndpointRef = 0   // порты держателя (huibridge)
var ptInPort = MIDIPortRef()
func toPT(_ msgs: [[UInt8]]) {
    if verbose { log("->PT   \(hex(msgs.flatMap { $0 }))") }
    guard linkCoreDst != 0 else { return }
    packet(msgs) { MIDISend(outPort, linkCoreDst, $0) }
}
func press(_ zone: Int, _ port: Int) -> [[UInt8]] {               // нажать+отпустить кнопку HUI
    [[0xB0, 0x0F, UInt8(zone)], [0xB0, 0x2F, UInt8(0x40 | port)], [0xB0, 0x0F, UInt8(zone)], [0xB0, 0x2F, UInt8(port)]]
}

// ---------- состояние HUI (что прислал Pro Tools) ----------
var led = [[Bool]](repeating: [Bool](repeating: false, count: 8), count: 8)   // [канал][порт]
// Один фейдер: прошивка iCON переводит свой единственный фейдер на канал, где нажали Select (лог: фейдер
// слал cc01/cc05). Мост всегда ведёт фейдер на канал 1 (= выделенная дорожка), а мотору отдаёт громкость
// канала 1 на тот канал, где фейдер iCON сейчас «стоит».
var iconFaderStrip = 0
var fader0: (hi: UInt8, lo: UInt8) = (0, 0)
func sendFaderToIcon() {
    var m: [[UInt8]] = [[0xB0, 0x00, fader0.hi], [0xB0, 0x20, fader0.lo]]
    if iconFaderStrip != 0 { m += [[0xB0, UInt8(iconFaderStrip), fader0.hi], [0xB0, UInt8(0x20 + iconFaderStrip), fader0.lo]] }
    toIcon(m)
}
var names = [[UInt8]?](repeating: nil, count: 8)
var zoneFromPT = 0, zoneFromIcon = 0
var assignText = "Pan "                            // дисплей назначения V-pot (слот 8)
var sideR = false                                  // Pro Tools сейчас показывает сторону R (мост держит L)
var ringL = [UInt8](repeating: 0, count: 8), ringR = [UInt8](repeating: 0, count: 8)
var ringRKnown = [Bool](repeating: false, count: 8)
var lastToggle = Date.distantPast                  // когда мост сам переключал L/R (ответы PT в это окно не кэшируем)
var probing = false
func inPanAssign() -> Bool { assignText.hasPrefix("Pan") }
let panToggle = press(0x0B, 2)

// ---------- PTSL: дорожки сессии и выделение ----------
var ptslUp = false
var tracks: [(name: String, fmt: String)] = []     // видимые дорожки в порядке HUI; fmt S/M/-
var selIndex = -1                                  // выделенная дорожка (индекс среди видимых)
var bankOffset: Int? = nil                         // индекс дорожки на канале 1 (если известен)
var probeStereo = [Bool?](repeating: nil, count: 8) // моно/стерео без PTSL (по кольцу R)
func isStereo(_ n: Int) -> Bool? {
    if ptslUp, let o = bankOffset, o + n < tracks.count { return tracks[o + n].fmt == "S" }
    return probeStereo[n]
}

// ---------- Панорама ----------
enum PanMode: String, CaseIterable { case balance, width, lr }
let modeFile = NSString(string: "~/.config/p1nano/huibridge-panmode").expandingTildeInPath
var panMode = PanMode(rawValue: (try? String(contentsOfFile: modeFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? .balance
var lrRight = false

func modeLabel() -> String {
    switch panMode { case .balance: return "Bal "; case .width: return "Wdth"; case .lr: return lrRight ? "PanR" : "PanL" }
}
func showAssign() {
    let text = inPanAssign() ? modeLabel() : assignText
    toIcon([[0xF0, 0x00, 0x00, 0x66, 0x05, 0x00, 0x10, 0x08] + Array((text + "    ").utf8.prefix(4)) + [0xF7]])
}
func setMode(_ m: PanMode) {
    panMode = m; lrRight = false
    try? FileManager.default.createDirectory(atPath: (modeFile as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try? m.rawValue.write(toFile: modeFile, atomically: true, encoding: .utf8)
    if sideR { toPT(panToggle) }
    log("режим панорамы: \(m.rawValue)")
    showAssign()
}

// Прочитать кольца стороны R (и моно/стерео без PTSL): на 0,25 с показать R и вернуть L.
var probeWork: DispatchWorkItem?
func scheduleProbe(_ delay: Double = 0.35) {
    probeWork?.cancel()
    let w = DispatchWorkItem {
        guard inPanAssign(), !sideR else { return }
        probing = true
        toPT(panToggle)
        after(0.25) { toPT(panToggle); after(0.1) { probing = false; flushTurns() } }
    }
    probeWork = w
    after(delay) { if !w.isCancelled { w.perform() } }
}

// Модель панорамы в щелчках (замер: край—край ровно 100 щелчков → −50…+50).
// a* — где L/R стоят в Pro Tools, v* — «виртуальные» положения без ограничения краями (точный возврат).
struct PanModel { var aL = 0, aR = 0, vL = 0, vR = 0, touched = Date.distantPast, valid = false }
var models = [PanModel](repeating: PanModel(), count: 8)
func ticks(fromRing r: UInt8) -> Int {
    if r & 0x40 != 0 { return 0 }
    let mid: [Int] = [50, 0, 3, 12, 25, 38, 50, 62, 75, 88, 97, 100]
    let k = Int(r & 0x0F); return (k >= 1 && k <= 11 ? mid[k] : 50) - 50
}
func ring(fromTicks t: Int) -> UInt8 {
    let p = t + 50
    if p == 50 { return 0x46 }
    let edges = [(0, 1), (6, 2), (18, 3), (31, 4), (43, 5), (56, 6), (68, 7), (81, 8), (93, 9), (99, 10), (100, 11)]
    for (hi, k) in edges where p <= hi { return UInt8(k) }
    return 11
}
func near(_ a: UInt8, _ b: UInt8) -> Bool { abs(Int(a & 0x0F) - Int(b & 0x0F)) <= 1 }
// Только одиночные щелчки: замер (measure.py) — шаг >1 в одном сообщении Pro Tools отрабатывает на ~70%
// (15 → ~11, 8 → ~6), а одиночные — точно при любом темпе, даже пачкой.
func huiSteps(_ d: Int, _ cc: UInt8) -> [[UInt8]] {
    Array(repeating: [0xB0, cc, d > 0 ? 0x41 : 0x01], count: abs(d))
}
// L и R отправляются одной пачкой: текущая сторона, переключение, другая сторона, переключение обратно
func sendLR(_ n: Int, _ dL: Int, _ dR: Int) {
    let cc = UInt8(0x40 + n)
    let first = sideR ? huiSteps(dR, cc) : huiSteps(dL, cc)
    let second = sideR ? huiSteps(dL, cc) : huiSteps(dR, cc)
    if second.isEmpty { if !first.isEmpty { toPT(first) } }
    else { toPT(first + panToggle + second + panToggle); lastToggle = Date() }
}

// Склейка поворотов: щелчки копятся и уходят пачкой раз в 15 мс.
var pendingTurn = [Int](repeating: 0, count: 8)
var lastProbeFor = [Date](repeating: .distantPast, count: 8)
var flushScheduled = false
func queueTurn(_ n: Int, _ d: Int) {
    pendingTurn[n] += d
    if !flushScheduled { flushScheduled = true; after(0.015) { flushScheduled = false; flushTurns() } }
}
func flushTurns() {
    if probing { return }                          // после пробы flushTurns позовут ещё раз
    for n in 0..<8 where pendingTurn[n] != 0 {
        let d = pendingTurn[n]; pendingTurn[n] = 0
        applyTurn(n, d)
    }
}

// Поворот ноба на канале n на d щелчков (уже склеенный).
func applyTurn(_ n: Int, _ d: Int) {
    let cc = UInt8(0x40 + n)
    guard inPanAssign(), isStereo(n) == true else { toPT(huiSteps(d, cc)); return }   // моно/не панорама — как есть
    if panMode == .lr {
        if lrRight == sideR { toPT(huiSteps(d, cc)) }
        else { toPT(panToggle + huiSteps(d, cc) + panToggle); lastToggle = Date() }
        models[n].valid = false
        if lrRight { ringRKnown[n] = false } else { ringL[n] = 0 }   // кольцо этой стороны пришлёт PT
        return
    }
    // R этой дорожки ещё не читали — сначала проба (один раз), повороты подождут в очереди
    if !ringRKnown[n] && Date().timeIntervalSince(lastProbeFor[n]) > 1.5 {
        lastProbeFor[n] = Date()
        pendingTurn[n] += d
        scheduleProbe(0)
        return
    }
    var m = models[n]
    let now = Date()
    let consistent = m.valid && ringRKnown[n] && (now.timeIntervalSince(m.touched) < 1.5 ||
        (near(ring(fromTicks: m.aL), ringL[n]) && near(ring(fromTicks: m.aR), ringR[n])))
    if !consistent {
        m.aL = ticks(fromRing: ringL[n])
        m.aR = ringRKnown[n] ? ticks(fromRing: ringR[n]) : 50          // R неизвестна — по умолчанию у стерео край
        m.vL = m.aL; m.vR = m.aR; m.valid = true
    }
    switch panMode {
    case .balance:
        if d > 0 && min(m.vL, m.vR) >= 50 { return }
        if d < 0 && max(m.vL, m.vR) <= -50 { return }
        m.vL += d; m.vR += d
    case .width:
        if d > 0 {
            if m.vL <= -50 && m.vR >= 50 { return }
            m.vL -= d; m.vR += d
        } else {
            if m.vL >= m.vR { return }
            m.vL -= d; m.vR += d
            if m.vL > m.vR { let c = (m.vL + m.vR) / 2; m.vL = c; m.vR = c }
        }
    case .lr: return
    }
    m.vL = max(-150, min(150, m.vL)); m.vR = max(-150, min(150, m.vR))
    let nL = max(-50, min(50, m.vL)), nR = max(-50, min(50, m.vR))
    var dL = nL - m.aL, dR = nR - m.aR
    if abs(nL) == 50 && dL != 0 { dL += nL > 0 ? 8 : -8 }     // упор в край — с запасом, модель снова точная
    if abs(nR) == 50 && dR != 0 { dR += nR > 0 ? 8 : -8 }
    m.aL = nL; m.aR = nR; m.touched = now
    models[n] = m
    ringL[n] = ring(fromTicks: nL); ringR[n] = ring(fromTicks: nR); ringRKnown[n] = true
    if verbose { log("pan[\(n)] \(panMode.rawValue) d=\(d) L=\(nL) R=\(nR) (вирт. \(m.vL)/\(m.vR))") }
    sendLR(n, dL, dR)
}

// Сброс панорамы канала n: стерео — L/R в края; моно — ровно центр (Default + V-Sel).
func resetPan(_ n: Int) {
    guard inPanAssign() else { return }
    pendingTurn[n] = 0
    if isStereo(n) == true {
        sendLR(n, -70, 70)
        models[n] = PanModel(aL: -50, aR: 50, vL: -50, vR: 50, touched: Date(), valid: true)
        ringL[n] = 0x01; ringR[n] = 0x0B; ringRKnown[n] = true
        log("сброс панорамы: канал \(n + 1) (стерео: края)")
    } else {
        let msgs: [[UInt8]] = [[0xB0, 0x0F, 0x0C], [0xB0, 0x2F, 0x41],              // Default держим
                               [0xB0, 0x0F, UInt8(n)], [0xB0, 0x2F, 0x45],           // V-Sel канала
                               [0xB0, 0x0F, UInt8(n)], [0xB0, 0x2F, 0x05],
                               [0xB0, 0x0F, 0x0C], [0xB0, 0x2F, 0x01]]               // Default отпустить
        toPT(sideR ? panToggle + msgs + panToggle : msgs)
        log("сброс панорамы: канал \(n + 1) (моно: центр)")
    }
    flash("Rst ")
}

var flashWork: DispatchWorkItem?
func flash(_ text: String) {
    toIcon([[0xF0, 0x00, 0x00, 0x66, 0x05, 0x00, 0x10, 0x08] + Array((text + "    ").utf8.prefix(4)) + [0xF7]])
    flashWork?.cancel()
    let w = DispatchWorkItem { showAssign() }
    flashWork = w
    after(1.2) { if !w.isCancelled { w.perform() } }
}

func command(_ c: Int) {
    switch c {
    case 112: setMode(.balance)
    case 113: setMode(.width)
    case 114: setMode(.lr)
    case 115:
        if panMode != .lr { setMode(.lr) }
        lrRight.toggle(); log("lr: сторона \(lrRight ? "R" : "L")"); showAssign()
    default: break
    }
}

// ---------- Банк за выделением ----------
// Зона 0x0A: порт 0 — канал влево, 1 — банк влево (8), 2 — канал вправо, 3 — банк вправо.
// Банк на 8 в Pro Tools привязан к страницам: «вправо» → следующее кратное 8, «влево» → предыдущее кратное 8
// (с 3 вправо = 8, влево = 0). Канал ±1 — относительно. Строим путь от o к t по этим правилам.
// У конца: «банк вправо» ведёт на начало последней страницы (с 44 из 45 дорожек → 40, т.е. назад),
// «канал вправо» упирается в последнюю дорожку.
func lastPage() -> Int { max(0, (tracks.count - 1) / 8 * 8) }
func pageRight(_ c: Int) -> Int { min((c / 8 + 1) * 8, lastPage()) }
func pageLeft(_ c: Int) -> Int { c % 8 == 0 ? max(0, c - 8) : (c / 8) * 8 }
func bankPath(from o: Int, to t: Int) -> [[UInt8]] {
    var out: [[UInt8]] = [], c = o, guardN = 0
    while c != t && guardN < 200 {
        guardN += 1
        if t > c { if pageRight(c) <= t && pageRight(c) > c { out += press(0x0A, 3); c = pageRight(c) } else { out += press(0x0A, 2); c += 1 } }
        else { if pageLeft(c) >= t && pageLeft(c) < c { out += press(0x0A, 1); c = pageLeft(c) } else { out += press(0x0A, 0); c -= 1 } }
    }
    return out
}
// Попросить Pro Tools заново прислать имена/кольца/фейдеры: сдвиг канала туда-обратно.
// У начала списка — сначала вправо, иначе влево (Pro Tools упирается в край, и смещение уехало бы).
// Pro Tools мог остаться на стороне R (например, мост перезапустили посреди пары переключений).
// Нажимаем Pan, смотрим ответ (дисплей «Pan »/«PanR») и, если надо, ещё раз — в итоге гарантированно L.
func ensureLeft() {
    guard huiAlive(), inPanAssign() else { return }
    toPT(panToggle)
    after(0.3) {
        // нажатие перевело L→R (значит, было L) — возвращаем; иначе было R и теперь уже L
        if sideR { toPT(panToggle); log("сторона Pro Tools: L (проверено)") }
        else { log("сторона Pro Tools: была R — теперь L") }
    }
}
func refreshFromPT() {
    guard huiAlive() else { return }
    let atStart = (bankOffset ?? 1) == 0
    toPT(atStart ? press(0x0A, 2) + press(0x0A, 0) : press(0x0A, 0) + press(0x0A, 2))
}
var followGen = 0
var lastPing = Date.distantPast
var startupUntil = Date.distantPast                    // Pro Tools шлёт ping раз в секунду — признак связи по HUI
func huiAlive() -> Bool { Date().timeIntervalSince(lastPing) < 2.5 }
func follow(_ t: Int, attempt: Int = 0) {
    guard t >= 0, t < tracks.count else { return }
    guard huiAlive() else { return }               // нет связи по HUI — повторим, когда появится (см. ping)
    guard Date() >= startupUntil else { return }   // идёт проверка стороны после подключения — банк поставит плановый вызов
    followGen += 1; let gen = followGen
    if let o = bankOffset, attempt < 3 {
        let d = t - o
        if d != 0 { toPT(bankPath(from: o, to: t)); bankOffset = t }
    } else {
        // банк неизвестен: в самое начало (Pro Tools упрётся в 0), потом вправо на t
        let home = Array(repeating: press(0x0A, 1), count: tracks.count / 8 + 2).flatMap { $0 }
        toPT(home + bankPath(from: 0, to: t)); bankOffset = t
    }
    // проверка: выделенная дорожка должна гореть Select на канале 1
    after(0.35) {
        guard gen == followGen, selIndex == t else { return }
        if led[0][1] { log("банк: выделенная дорожка \(t + 1) «\(tracks[t].name)» на канале 1"); return }
        if let k = (1..<8).first(where: { led[$0][1] }), attempt < 2 {
            bankOffset = t - k; log("банк: поправка на \(k)"); follow(t, attempt: attempt + 1)
        } else if attempt < 3 {
            bankOffset = nil; log("банк: не совпало — выставляю от начала"); follow(t, attempt: 3)
        } else { bankOffset = nil; log("банк: не удалось поставить дорожку \(t + 1) на канал 1") }
    }
}

// ---------- помощник PTSL (ptslwatch.py) ----------
var helper: Process?
var helperBuf = Data()
var helperIn: FileHandle?
func toHelper(_ line: String) { helperIn?.write((line + "\n").data(using: .utf8)!) }
var jogLed = [false, false]                        // Scrub (зона 0x0D порт 5), Shuttle (порт 6) — горят в Pro Tools
func startHelper() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    p.arguments = ["-I", HERE + "/../ptsl/ptslwatch.py"]
    let pipe = Pipe(), inPipe = Pipe()
    p.standardOutput = pipe
    p.standardInput = inPipe
    helperIn = inPipe.fileHandleForWriting
    p.standardError = FileHandle.nullDevice
    pipe.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        DispatchQueue.main.async {
            helperBuf.append(d)
            while let i = helperBuf.firstIndex(of: 0x0A) {
                let line = String(decoding: helperBuf[helperBuf.startIndex..<i], as: UTF8.self)
                helperBuf.removeSubrange(helperBuf.startIndex...i)
                helperLine(line)
            }
        }
    }
    p.terminationHandler = { _ in
        DispatchQueue.main.async { ptslUp = false; log("PTSL-помощник завершился — перезапуск через 3 с"); after(3) { startHelper() } }
    }
    do { try p.run(); helper = p } catch { log("не запустить PTSL-помощник: \(error)") }
}
func helperLine(_ line: String) {
    if line.hasPrefix("PT UP") { ptslUp = true; log("PTSL: Pro Tools на связи") }
    else if line.hasPrefix("PT DOWN") {
        if ptslUp { log("PTSL: Pro Tools недоступен") }
        ptslUp = false; bankOffset = nil; tracks = []; selIndex = -1; followGen += 1   // сессии нет — ничего не выставляем
    }
    else if line.hasPrefix("TRACKS ") {
        if let data = line.dropFirst(7).data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [[String]] {
            let new = arr.map { (name: $0[0], fmt: $0[1]) }
            if new.map({ $0.name }) != tracks.map({ $0.name }) { bankOffset = nil }   // дорожки поменялись — банк перепроверим
            tracks = new
            log("PTSL: дорожек \(tracks.count)")
        }
    } else if line.hasPrefix("SEL ") {
        let t = Int(line.dropFirst(4)) ?? -1
        selIndex = t
        if t >= 0 { follow(t) }
    }
}

// ---------- Pro Tools → контроллер ----------
func fromPT(_ msg: [UInt8]) {
    let st = msg[0]
    if msg == [0x90, 0x00, 0x00] {                                                // ping
        toPT([[0x90, 0x00, 0x7F]])
        let wasAlive = huiAlive(); lastPing = Date()
        if !wasAlive {
            log("HUI: Pro Tools на связи"); bankOffset = nil
            startupUntil = Date().addingTimeInterval(1.35)
            after(0.5) { ensureLeft() }
            after(1.4) {                                    // после проверки стороны (≈0,6 с)
                if selIndex >= 0 { follow(selIndex) }
                else { refreshFromPT() }                            // попросить Pro Tools заново прислать имена/кольца
            }
        }
        return
    }
    if st == 0xB0 && msg.count == 3 {
        let cc = Int(msg[1]), v = msg[2]
        switch cc {
        case 0x0C: zoneFromPT = Int(v); return
        case 0x2C:
            let z = zoneFromPT, p = Int(v & 0x0F)
            if z < 8 && p < 8 { led[z][p] = v & 0x40 != 0 }
            if z == 0x0D && (p == 5 || p == 6) { jogLed[p - 5] = v & 0x40 != 0 }
            toIcon([[0xB0, 0x0C, UInt8(z)], msg]); return
        case 0x00...0x07, 0x20...0x27:                  // фейдеры: контроллеру — только канал 1 (см. iconFaderStrip)
            let n = cc & 0x0F
            guard n == 0 else { return }
            if cc < 0x20 { fader0.hi = v } else { fader0.lo = v }
            toIcon([msg])
            if iconFaderStrip != 0 { toIcon([[0xB0, UInt8((cc & 0xF0) | iconFaderStrip), v]]) }
            return
        case 0x10...0x17:
            let n = cc - 0x10
            let quiet = Date().timeIntervalSince(lastToggle) > 0.6
            if sideR {
                if quiet || probing { ringR[n] = v; ringRKnown[n] = true }
                if probing { probeStereo[n] = v != 0 }
                do {                                          // мост всегда держит PT на L — кольца R контроллеру не показываем
                    if vMon != 0 { packet([msg]) { MIDIReceived(vMon, $0) } }   // (зеркало для тестов видит всё)
                    return
                }
            } else if quiet { ringL[n] = v }
            toIcon([msg]); return
        default: break
        }
    }
    if st == 0xF0 && msg.count >= 13 && Array(msg[1...6]) == [0x00, 0x00, 0x66, 0x05, 0x00, 0x10] {
        let n = Int(msg[7])
        if n < 8 {                                                   // имя канала
            if names[n] != msg {
                models[n].valid = false; ringRKnown[n] = false; probeStereo[n] = nil
                if !ptslUp { scheduleProbe() }       // без PTSL моно/стерео узнаём пробой; с PTSL R прочитаем лениво
            }
            names[n] = msg
            toIcon([msg]); return
        }
        if n == 8 {                                                  // дисплей назначения V-pot
            assignText = String(decoding: msg[8..<(msg.count - 1)], as: UTF8.self)
            let wasR = sideR
            sideR = assignText == "PanR"
            if verbose && wasR != sideR { log("дисплей назначения: «\(assignText)»") }
            showAssign(); return
        }
    }
    toIcon([msg])
}

// ---------- контроллер → Pro Tools ----------
func fromIcon(_ msg: [UInt8]) {
    let kind = msg[0] & 0xF0
    // кнопки моста: CC 112–119 на 16-м канале (или Note 112–119) — в Pro Tools не пускаем
    if msg.count == 3 && msg[0] == 0xBF {                      // 16-й канал CC — только кнопки моста (отпускание шлёт BF 00 00)
        if (112...119).contains(msg[1]) && msg[2] > 0 { command(Int(msg[1])) }
        return
    }
    if msg.count == 3 && (112...119).contains(msg[1]) && (kind == 0x90 || kind == 0x80) {
        if kind == 0x90 && msg[2] > 0 { command(Int(msg[1])) }
        return
    }
    if msg[0] == 0xB0 && msg.count == 3 {
        let cc = Int(msg[1]), v = msg[2]
        switch cc {
        case 0x00...0x07, 0x20...0x27:                  // фейдер iCON с любого канала → канал 1
            let n = cc & 0x0F
            if n != iconFaderStrip { iconFaderStrip = n }
            toPT([[0xB0, UInt8(cc & 0xF0), v]]); return
        case 0x0F: zoneFromIcon = Int(v); return
        case 0x2F:
            let z = zoneFromIcon, port = Int(v & 0x0F), down = v & 0x40 != 0
            if z < 8 && port == 0 {                     // касание фейдера (с любого канала) → канал 1
                iconFaderStrip = z
                toPT([[0xB0, 0x0F, 0x00], msg]); return
            }
            if z < 8 && port == 1 && down && z != iconFaderStrip {   // Select на iCON переводит его фейдер на этот канал
                iconFaderStrip = z
                after(0.05) { sendFaderToIcon() }
            }
            // нажатие ноба (MON N = канал N, порт 4): lr — сторона, balance/width — сброс панорамы
            if z < 8 && port == 4 && inPanAssign() {
                if down {
                    if panMode == .lr && isStereo(z) == true { lrRight.toggle(); log("lr: сторона \(lrRight ? "R" : "L")"); showAssign() }
                    else { resetPan(z) }                 // у моно в lr стороны нет — нажатие сбрасывает в центр
                }
                return
            }
            // кнопка Pan, когда ноби уже на панораме: Pro Tools держим на L, сторону помнит мост
            if z == 0x0B && port == 2 && inPanAssign() {
                if down && panMode == .lr { lrRight.toggle(); log("lr: сторона \(lrRight ? "R" : "L")"); showAssign() }
                return
            }
            // ручное листание банка с контроллера — учитываем сдвиг
            if z == 0x0A && down, let o = bankOffset {
                let n = [0: o - 1, 1: pageLeft(o), 2: min(o + 1, max(0, tracks.count - 1)), 3: pageRight(o)][port] ?? o
                bankOffset = max(0, min(max(0, tracks.count - 1), n))
            }
            toPT([[0xB0, 0x0F, UInt8(z)], msg]); return
        case 0x40...0x47:
            let d = Int(v & 0x3F) * (v & 0x40 != 0 ? 1 : -1)
            if d != 0 { queueTurn(cc - 0x40, d) }
            return
        case 0x0D:                                   // колесо: Scrub/Shuttle — штатно, иначе навигация через PTSL
            if jogLed[0] || jogLed[1] || !ptslUp { toPT([msg]); return }
            let d = Int(v & 0x3F) * (v & 0x40 != 0 ? 1 : -1)
            if d != 0 { toHelper("JOG \(d)") }
            return
        default: break
        }
    }
    toPT([msg])
}

func connectIcon() {
    var s: MIDIEndpointRef = 0, d: MIDIEndpointRef = 0
    for i in 0..<MIDIGetNumberOfSources() where iconPort(epName(MIDIGetSource(i))) == DAW { s = MIDIGetSource(i) }
    for i in 0..<MIDIGetNumberOfDestinations() where iconPort(epName(MIDIGetDestination(i))) == DAW { d = MIDIGetDestination(i) }
    if s != iconSrc {
        if iconSrc != 0 { MIDIPortDisconnectSource(inPort, iconSrc) }
        if s != 0 { MIDIPortConnectSource(inPort, s, nil) }
    }
    if (s != 0) != (iconSrc != 0) {
        log(s != 0 ? "iCON подключён" : "iCON отключён — жду")
        if s != 0 { after(1.0) { refreshFromPT(); showAssign() } }     // переткнули — пусть Pro Tools пришлёт всё заново
    }
    iconSrc = s; iconDst = d
    // порты держателя
    var ls: MIDIEndpointRef = 0, ld: MIDIEndpointRef = 0
    for i in 0..<MIDIGetNumberOfSources() where epName(MIDIGetSource(i)) == "P1 HUI Link PT" { ls = MIDIGetSource(i) }
    for i in 0..<MIDIGetNumberOfDestinations() where epName(MIDIGetDestination(i)) == "P1 HUI Link Core" { ld = MIDIGetDestination(i) }
    if ls != linkPTSrc {
        if linkPTSrc != 0 { MIDIPortDisconnectSource(ptInPort, linkPTSrc) }
        if ls != 0 { MIDIPortConnectSource(ptInPort, ls, nil) }
    }
    if (ls != 0 && ld != 0) != (linkPTSrc != 0 && linkCoreDst != 0) { log(ls != 0 && ld != 0 ? "держатель порта найден" : "держатель порта не найден — жду") }
    linkPTSrc = ls; linkCoreDst = ld
}

func copyList(_ lp: UnsafePointer<MIDIPacketList>) -> [[UInt8]] { lp.unsafeSequence().map { Array($0.bytes()) } }

MIDIClientCreateWithBlock("P1 HUI Bridge" as CFString, &client) { n in
    if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { connectIcon(); connectSpy() } }
}
MIDIInputPortCreateWithBlock(client, "pt-in" as CFString, &ptInPort) { lp, _ in
    let c = copyList(lp)
    DispatchQueue.main.async { for x in c { ptParser.feed(x, fromPT) } }
}
MIDISourceCreate(client, "P1 HUI Bridge MON" as CFString, &vMon)
MIDIDestinationCreateWithBlock(client, "P1 HUI Bridge TEST" as CFString, &vTest) { lp, _ in
    let c = copyList(lp)
    DispatchQueue.main.async { for x in c {
        if verbose { log("TEST   \(hex(x))") }
        if x == [0xF0, 0x7D, 0x01, 0xF7] { toPT(panToggle); continue }   // служебное: Pan напрямую в Pro Tools
        if x.count >= 4 && x[0] == 0xF0 && x[1] == 0x7D && x[2] == 0x02 {     // служебное: сырые байты B0 … в Pro Tools
            let body = Array(x[3..<(x.count - 1)])
            toPT(stride(from: 0, to: body.count - 1, by: 2).map { [0xB0, body[$0], body[$0 + 1]] }); continue
        }
        testParser.feed(x, fromIcon)
    } }
}
MIDIInputPortCreateWithBlock(client, "icon-in" as CFString, &inPort) { lp, _ in
    let c = copyList(lp)
    DispatchQueue.main.async {
        for x in c {
            if x != [0x90, 0x00, 0x7F] { logIcon("ICON П\(DAW) " + hex(x)) }
            iconParser.feed(x, fromIcon)
        }
    }
}
// Остальные порты iCON — только в лог: видно, если контроллер стоит не на нужном слоте DAW
var spyPort = MIDIPortRef()
var spySrcs: [MIDIEndpointRef] = []
MIDIInputPortCreateWithBlock(client, "icon-spy1" as CFString, &spyPort) { lp, ref in
    let c = copyList(lp); let n = Int(bitPattern: ref)
    DispatchQueue.main.async { for x in c where x != [0x90, 0x00, 0x7F] { logIcon("ICON П\(n) (не DAW \(DAW)!) " + hex(x)) } }
}
func connectSpy() {
    for s in spySrcs { MIDIPortDisconnectSource(spyPort, s) }
    spySrcs = []
    for i in 0..<MIDIGetNumberOfSources() {
        let e = MIDIGetSource(i), nm = epName(e)
        if let n = iconPort(nm), n != DAW {
            MIDIPortConnectSource(spyPort, e, UnsafeMutableRawPointer(bitPattern: n)); spySrcs.append(e)
        }
    }
}
MIDIOutputPortCreate(client, "icon-out" as CFString, &outPort)
connectIcon()
connectSpy()
startHelper()
log("huicore запущен: Pro Tools ⇄ «\(ICON)», режим панорамы: \(panMode.rawValue)")
RunLoop.main.run()
