// huibridge — мост HUI между Pro Tools и iCON P1-Nano (DAW 2 = «iCON P1-Nano Порт 2»).
//
// Зачем:
//  1. Прошивка P1-Nano в HUI не отвечает на ping Pro Tools (90 00 00 -> ждёт 90 00 7F),
//     из-за этого Pro Tools раз в несколько секунд пишет «unable to communicate with HUI».
//     Мост отвечает на ping сам.
//  2. Следование за выделением: Pro Tools шлёт на HUI лампочку Select для выделенной дорожки
//     в текущем банке из 8. Мост меняет местами канал 0 контроллера (фейдер + ноб 1) и канал
//     выделенной дорожки, поэтому фейдер и первый ноб всегда управляют выделенной дорожкой.
//
// В Pro Tools: Setup → Peripherals → MIDI Controllers: HUI, Receive From / Send To = «P1 HUI Bridge».
//   huibridge [-v]     (-v — печатать весь трафик)
import CoreMIDI
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let verbose = CommandLine.arguments.contains("-v")
let ICON = "iCON P1-Nano Порт 2"
let VNAME = "P1 HUI Bridge"

func ts() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: Date()) }
func log(_ s: String) { print("\(ts()) \(s)") }
func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02X", $0) }.joined(separator: " ") }
func epName(_ r: MIDIEndpointRef) -> String {
    var cf: Unmanaged<CFString>?; MIDIObjectGetStringProperty(r, kMIDIPropertyDisplayName, &cf)
    return (cf?.takeRetainedValue() as String?) ?? "?"
}

// ---------- разбор MIDI-потока (running status, sysex) ----------
final class Parser {
    var status: UInt8 = 0, data: [UInt8] = [], sysex: [UInt8]? = nil
    func feed(_ bytes: [UInt8], _ out: ([UInt8]) -> Void) {
        for b in bytes {
            if b >= 0xF8 { out([b]); continue }                      // realtime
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

// ---------- состояние ----------
var sel = 0                              // канал Pro Tools, который сейчас «сидит» на канале 0 контроллера
func map(_ n: Int) -> Int { n == sel ? 0 : (n == 0 ? sel : n) }   // перестановка 0 <-> sel (симметрична)
var faderHi = [UInt8](repeating: 0, count: 8), faderLo = [UInt8](repeating: 0, count: 8)
var ring = [UInt8](repeating: 0, count: 8)
var led = [[Bool]](repeating: [Bool](repeating: false, count: 8), count: 8)   // [канал][порт]
var names = [[UInt8]?](repeating: nil, count: 8)
var zoneFromPT = 0, zoneFromIcon = 0
var pressedTo: [Int: Int] = [:]                    // (зона*8+порт) нажатой кнопки -> куда отправили в Pro Tools

// ---------- MIDI ----------
var client = MIDIClientRef()
var iconSrc: MIDIEndpointRef = 0, iconDst: MIDIEndpointRef = 0
var vSrc = MIDIEndpointRef(), vDst = MIDIEndpointRef()
var vMon = MIDIEndpointRef()                       // «P1 HUI Bridge MON» — копия всего, что уходит на контроллер
var inPort = MIDIPortRef(), outPort = MIDIPortRef()
let ptParser = Parser(), iconParser = Parser()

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
func toPT(_ msgs: [[UInt8]]) {
    if verbose { log("->PT   \(hex(msgs.flatMap { $0 }))") }
    packet(msgs) { MIDIReceived(vSrc, $0) }
}

// ---------- Панорама: 3 режима ----------
// HUI сам умеет крутить только одну сторону стерео-панорамы; кнопка Pan (зона 0x0B, порт 2) переключает
// ВСЕ ноби между L и R (на дисплее «Pan » / «PanR»). Кольцо: 0x01 (лево) … 0x06 (центр) … 0x0B (право).
// Моно-дорожка: в режиме R кольцо = 0x00 (так мост и узнаёт, где стерео).
//   balance — ноб двигает L и R вместе (как в Ableton)        [по умолчанию]
//   width   — ноб сводит L/R к центру (моно) или разводит (стерео)
//   lr      — ноб крутит одну сторону, нажатие на ноб переключает L/R
// Кнопки моста (экран User 2 = кнопка «5», ячейки 173–176 = CC 112–115 на 16-м канале):
//   112 Bal, 113 Wide, 114 L/R, 115 сторона L<>R.  Нажатие на ноб: в lr — сторона, в balance/width — сброс панорамы.
//   (Команды 116–119 — центр/follow/следующий/пересинхронизация — есть в коде, на кнопки не назначены.)
enum PanMode: String, CaseIterable { case balance, width, lr }
let modeFile = NSString(string: "~/.config/p1nano/huibridge-panmode").expandingTildeInPath
var panMode = PanMode(rawValue: (try? String(contentsOfFile: modeFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") ?? .balance
var sideR = false                                  // Pro Tools сейчас показывает правую сторону (держим L)
var lrRight = false                                // режим lr: ноб крутит правую сторону стерео
var assignText = "Pan "                            // текст дисплея назначения V-pot (слот 8)
var ringL = [UInt8](repeating: 0, count: 8), ringR = [UInt8](repeating: 0, count: 8)
var stereo = [Bool?](repeating: nil, count: 8)
var probeWork: DispatchWorkItem?
var lastToggle = Date.distantPast                  // когда мост сам последний раз переключал L/R
var probing = false

let panToggle: [[UInt8]] = [[0xB0, 0x0F, 0x0B], [0xB0, 0x2F, 0x42], [0xB0, 0x0F, 0x0B], [0xB0, 0x2F, 0x02]]
func inPanAssign() -> Bool { assignText.hasPrefix("Pan") }

func modeLabel() -> String {
    switch panMode { case .balance: return "Bal "; case .width: return "Wdth"; case .lr: return lrRight ? "PanR" : "PanL" }
}
func showAssign() {
    let text = inPanAssign() ? modeLabel() : assignText
    toIcon([[0xF0, 0x00, 0x00, 0x66, 0x05, 0x00, 0x10, 0x08] + Array(text.utf8.prefix(4)) + [0xF7]])
}
func setMode(_ m: PanMode) {
    panMode = m
    lrRight = false
    try? FileManager.default.createDirectory(atPath: (modeFile as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try? m.rawValue.write(toFile: modeFile, atomically: true, encoding: .utf8)
    if m != .lr && sideR { toPT(panToggle) }       // в balance/width держим Pro Tools на стороне L
    log("режим панорамы: \(m.rawValue)")
    showAssign()
}

// Узнать, какие из 8 дорожек стерео: на миг включить R (Pro Tools пришлёт кольца R) и вернуть.
// refresh=true — только перечитать кольца L/R после наших операций (стерео-флаги не сбрасываем)
func scheduleProbe(refresh: Bool = false, after: Double = 0.4) {
    probeWork?.cancel()
    let w = DispatchWorkItem {
        guard inPanAssign() else { return }
        if !refresh { stereo = [Bool?](repeating: nil, count: 8) }
        probing = true
        toPT(panToggle)                                   // показать R: Pro Tools пришлёт кольца R
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            toPT(panToggle); probing = false
        }
    }
    probeWork = w
    DispatchQueue.main.asyncAfter(deadline: .now() + after, execute: w)
}

// Модель панорамы в щелчках ноба (замерено: от крайнего L до крайнего R ровно 100 щелчков → -50…+50).
// a* — где сейчас стоят L/R в Pro Tools, v* — «виртуальные» положения без ограничения краями:
// так при возврате ноба картинка восстанавливается точно (как баланс в Ableton).
struct PanModel { var aL = 0, aR = 0, vL = 0, vR = 0, touched = Date.distantPast, valid = false }
var models = [PanModel](repeating: PanModel(), count: 8)

// кольцо HUI -> примерное положение в щелчках (середина диапазона, замерено)
func ticks(fromRing r: UInt8) -> Int {
    if r & 0x40 != 0 { return 0 }                       // отметка центра — ровно центр
    let mid: [Int] = [0, 0, 3, 12, 25, 38, 50, 62, 75, 88, 97, 100]
    let k = Int(r & 0x0F); return (k >= 1 && k <= 11 ? mid[k] : 50) - 50
}
// положение в щелчках -> какое кольцо покажет Pro Tools
func ring(fromTicks t: Int) -> UInt8 {
    let p = t + 50
    if p == 50 { return 0x46 }
    let edges = [(0, 1), (6, 2), (18, 3), (31, 4), (43, 5), (56, 6), (68, 7), (81, 8), (93, 9), (99, 10), (100, 11)]
    for (hi, k) in edges where p <= hi { return UInt8(k) }
    return 11
}
// кольца «почти совпадают» (±1 шаг): кольцо грубое, а модель точнее — не сбрасываем её из-за округления
func near(_ a: UInt8, _ b: UInt8) -> Bool { abs(Int(a & 0x0F) - Int(b & 0x0F)) <= 1 }
func huiSteps(_ d: Int, _ cc: UInt8) -> [[UInt8]] {     // знаковые щелчки -> сообщения V-pot (до 15 за раз)
    var left = abs(d), out: [[UInt8]] = []
    while left > 0 { let s = min(left, 15); out.append([0xB0, cc, UInt8(s) | (d > 0 ? 0x40 : 0)]); left -= s }
    return out
}

// Поворот ноба на канале Pro Tools n, v — байт HUI (бит 0x40 = по часовой, младшие биты — шаг).
func turnPan(_ n: Int, _ v: UInt8) -> Bool {
    guard inPanAssign(), stereo[n] == true else { return false }
    if panMode == .lr {
        // В режиме R Pro Tools теряет отдельные повороты — поэтому R крутим пачкой: переключить, повернуть, вернуть.
        let wantR = lrRight
        if wantR == sideR { return false }                       // Pro Tools уже на нужной стороне
        toPT(panToggle + [[0xB0, UInt8(0x40 + n), v]] + panToggle); lastToggle = Date()
        models[n].valid = false
        scheduleProbe(refresh: true, after: 0.8)
        return true
    }
    let d = Int(v & 0x0F) * (v & 0x40 != 0 ? 1 : -1)
    guard d != 0 else { return true }
    var m = models[n]
    let now = Date()
    // модель актуальна, если только что крутили или кольца совпадают с тем, что мы туда поставили
    let consistent = m.valid && (now.timeIntervalSince(m.touched) < 1.5 ||
        (near(ring(fromTicks: m.aL), ringL[n]) && near(ring(fromTicks: m.aR), ringR[n])))
    if !consistent {
        m.aL = ticks(fromRing: ringL[n]); m.aR = ticks(fromRing: ringR[n])
        m.vL = m.aL; m.vR = m.aR; m.valid = true
    }
    switch panMode {
    case .balance:                                         // обе стороны вместе
        if d > 0 && min(m.vL, m.vR) >= 50 { return true }  // обе уже справа — дальше некуда
        if d < 0 && max(m.vL, m.vR) <= -50 { return true }
        m.vL += d; m.vR += d
    case .width:                                           // по часовой шире, против — к моно
        if d > 0 {
            if m.vL <= -50 && m.vR >= 50 { return true }
            m.vL -= d; m.vR += d
        } else {
            if m.vL >= m.vR { return true }
            m.vL -= d; m.vR += d
            if m.vL > m.vR { let c = (m.vL + m.vR) / 2; m.vL = c; m.vR = c }
        }
    case .lr: return false
    }
    m.vL = max(-150, min(150, m.vL)); m.vR = max(-150, min(150, m.vR))
    let nL = max(-50, min(50, m.vL)), nR = max(-50, min(50, m.vR))
    var dL = nL - m.aL, dR = nR - m.aR
    // дошли до края — дослать 8 щелчков: Pro Tools упрётся в настоящий край, и модель снова точная
    // (кольцо грубое, стартовая оценка может ошибаться на ±5 щелчков)
    if abs(nL) == 50 && dL != 0 { dL += nL > 0 ? 8 : -8 }
    if abs(nR) == 50 && dR != 0 { dR += nR > 0 ? 8 : -8 }
    m.aL = nL; m.aR = nR; m.touched = now
    models[n] = m
    if verbose { log("pan[\(n)] \(panMode.rawValue) d=\(d) L=\(nL) R=\(nR) (вирт. \(m.vL)/\(m.vR))") }
    ringL[n] = ring(fromTicks: nL); ringR[n] = ring(fromTicks: nR)
    let cc = UInt8(0x40 + n)
    let first = sideR ? huiSteps(dR, cc) : huiSteps(dL, cc)
    let second = sideR ? huiSteps(dL, cc) : huiSteps(dR, cc)
    if second.isEmpty { if !first.isEmpty { toPT(first) } }
    else { toPT(first + panToggle + second + panToggle); lastToggle = Date() }
    scheduleProbe(refresh: true, after: 0.8)
    return true
}

// ---------- Команды кнопок моста ----------
var followSel = true                               // фейдер/ноб 1 следуют за выделенной дорожкой
var flashWork: DispatchWorkItem?
func flash(_ text: String) {                       // показать надпись на дисплее назначения 1,2 с
    let t = String((text + "    ").prefix(4))
    toIcon([[0xF0, 0x00, 0x00, 0x66, 0x05, 0x00, 0x10, 0x08] + Array(t.utf8) + [0xF7]])
    flashWork?.cancel()
    let w = DispatchWorkItem { showAssign() }
    flashWork = w
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: w)
}

func command(_ c: Int) {
    switch c {
    case 112: setMode(.balance)
    case 113: setMode(.width)
    case 114: setMode(.lr)
    case 115:                                      // сторона L/R (имеет смысл в режиме lr)
        if panMode != .lr { setMode(.lr) }
        lrRight.toggle(); log("lr: сторона \(lrRight ? "R" : "L")"); showAssign()
    case 116: centerPan(sel)
    case 117:
        followSel.toggle()
        log("следование за выделением: \(followSel ? "вкл" : "выкл")")
        if !followSel { setSel(0) } else if let z = (0..<8).first(where: { led[$0][1] }) { setSel(z) }
        flash(followSel ? "Fol+" : "Fol-")
    case 118:
        let all = PanMode.allCases
        setMode(all[(all.firstIndex(of: panMode)! + 1) % all.count])
    case 119: resyncAll()
    default: break
    }
}

// Сброс панорамы дорожки (канал Pro Tools n): стерео — L в крайнее левое, R в крайнее правое; моно — ровно центр.
func centerPan(_ n: Int) {
    guard inPanAssign() else { flash("Pan?"); return }
    let cc = UInt8(0x40 + n)
    if stereo[n] == true {
        let first = sideR ? huiSteps(70, cc) : huiSteps(-70, cc)
        let second = sideR ? huiSteps(-70, cc) : huiSteps(70, cc)
        toPT(first + panToggle + second + panToggle); lastToggle = Date()
        models[n] = PanModel(aL: -50, aR: 50, vL: -50, vR: 50, touched: Date(), valid: true)
        ringL[n] = 0x01; ringR[n] = 0x0B
        scheduleProbe(refresh: true, after: 0.8)
        log("центр панорамы: канал \(n + 1) (стерео: края)")
    } else {
        // моно: грубо по кольцу, потом добиваем по одному щелчку, пока Pro Tools не покажет отметку центра 0x46
        toPT(huiSteps(-ticks(fromRing: ringL[n]), cc))
        // кольцо 6 без отметки центра = «рядом с центром», сторона неизвестна: идём в одну сторону,
        // а если вышли из зоны 6 — разворачиваемся
        var dir = 1
        func nudge(_ left: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                let r = ringL[n]
                if r == 0x46 || left == 0 { log("центр панорамы: канал \(n + 1) (моно) кольцо \(String(format: "%02X", r))"); return }
                let k = Int(r & 0x0F)
                if k > 6 { dir = -1 } else if k < 6 { dir = 1 }
                toPT([[0xB0, cc, dir > 0 ? 0x41 : 0x01]])
                nudge(left - 1)
            }
        }
        nudge(40)
    }
    flash("Ctr ")
}

// Пересинхронизация: перечитать стерео/кольца и заново отправить контроллеру всё, что знаем.
func resyncAll() {
    if sideR { toPT(panToggle) }
    for i in 0..<8 { resyncIconStrip(i) }
    scheduleProbe(after: 0.2)
    log("пересинхронизация")
    flash("Sync")
}

// Отправить контроллеру состояние канала i контроллера (= канал Pro Tools map(i)).
func resyncIconStrip(_ i: Int) {
    let n = map(i)
    var m: [[UInt8]] = [[0xB0, UInt8(i), faderHi[n]], [0xB0, UInt8(0x20 + i), faderLo[n]], [0xB0, UInt8(0x10 + i), ring[n]]]
    for p in 0..<8 { m.append([0xB0, 0x0C, UInt8(i)]); m.append([0xB0, 0x2C, UInt8(p) | (led[n][p] ? 0x40 : 0)]) }
    if var nm = names[n] { nm[7] = UInt8(i); m.append(nm) }
    toIcon(m)
}

func setSel(_ n: Int) {
    guard n != sel else { return }
    let old = sel
    sel = n
    log("выделен канал \(n + 1) банка -> фейдер/ноб 1")
    for i in Set([0, old, n]) { resyncIconStrip(i) }
}

// Pro Tools -> контроллер
func fromPT(_ msg: [UInt8]) {
    let st = msg[0]
    if msg == [0x90, 0x00, 0x00] { toPT([[0x90, 0x00, 0x7F]]); return }          // ping
    if st == 0xB0 && msg.count == 3 {
        let cc = Int(msg[1]), v = msg[2]
        switch cc {
        case 0x0C: zoneFromPT = Int(v); return                                       // ждём порт
        case 0x2C:
            let z = zoneFromPT, p = Int(v & 0x0F), on = v & 0x40 != 0
            if z < 8 && p < 8 {
                led[z][p] = on
                if p == 1 && on { toIcon([[0xB0, 0x0C, UInt8(map(z))], msg]); if followSel { setSel(z) }; return }
                // выделение сняли / дорожка ушла из банка: если в банке не выделено ничего — фейдер на канал 1
                if p == 1 && !on && z == sel {
                    toIcon([[0xB0, 0x0C, UInt8(map(z))], msg])
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        guard followSel, !led[sel][1] else { return }
                        setSel((0..<8).first(where: { led[$0][1] }) ?? 0)
                    }
                    return
                }
                toIcon([[0xB0, 0x0C, UInt8(map(z))], msg]); return
            }
            toIcon([[0xB0, 0x0C, UInt8(z)], msg]); return
        case 0x00...0x07: faderHi[cc] = v; toIcon([[0xB0, UInt8(map(cc)), v]]); return
        case 0x20...0x27: faderLo[cc - 0x20] = v; toIcon([[0xB0, UInt8(0x20 + map(cc - 0x20)), v]]); return
        case 0x10...0x17:
            let n = cc - 0x10
            // сразу после наших переключений L/R ответы Pro Tools приходят с задержкой и путают стороны —
            // в это окно кэш колец не трогаем (значения мост уже знает сам), только определяем стерео
            let quiet = Date().timeIntervalSince(lastToggle) > 0.6
            if sideR { if quiet { ringR[n] = v }; if inPanAssign() && probing { stereo[n] = v != 0 } }
            else { if quiet { ringL[n] = v }; ring[n] = v }
            toIcon([[0xB0, UInt8(0x10 + map(n)), v]]); return
        default: break
        }
    }
    // имя канала: F0 00 00 66 05 00 10 nn c c c c F7
    if st == 0xF0 && msg.count >= 13 && Array(msg[1...6]) == [0x00, 0x00, 0x66, 0x05, 0x00, 0x10] && msg[7] < 8 {
        let n = Int(msg[7])
        if names[n] != msg { models[n].valid = false; scheduleProbe() }   // сменился банк/дорожка
        names[n] = msg
        var m = msg; m[7] = UInt8(map(n)); toIcon([m]); return
    }
    // дисплей назначения V-pot (слот 8): «Pan », «PanR», «SndA»…
    if st == 0xF0 && msg.count >= 13 && Array(msg[1...6]) == [0x00, 0x00, 0x66, 0x05, 0x00, 0x10] && msg[7] == 8 {
        assignText = String(decoding: msg[8..<(msg.count - 1)], as: UTF8.self)
        let wasR = sideR
        sideR = assignText == "PanR"
        if wasR && !sideR && verbose { log("стерео: " + stereo.map { $0 == nil ? "?" : ($0! ? "S" : "m") }.joined()) }
        showAssign(); return
    }
    toIcon([msg])
}

// контроллер -> Pro Tools
func fromIcon(_ msg: [UInt8]) {
    // кнопки моста (User 2, нижние 8 ячеек экрана): CC 112–119 на 16-м канале или Note 112–119 — в Pro Tools не пускаем
    let kind = msg[0] & 0xF0
    if msg.count == 3 && (112...119).contains(msg[1]) &&
        ((msg[0] == 0xBF) || kind == 0x90 || kind == 0x80) {
        if (msg[0] == 0xBF || kind == 0x90) && msg[2] > 0 { command(Int(msg[1])) }
        return
    }
    if msg[0] == 0xB0 && msg.count == 3 {
        let cc = Int(msg[1]), v = msg[2]
        switch cc {
        case 0x0F: zoneFromIcon = Int(v); return
        case 0x2F:
            let z = zoneFromIcon
            // нажатие на ноб (MON N = канал N, порт 4): в режиме lr переключает L/R
            let press = v & 0x40 != 0
            // нажатие на ноб (MON N): в режиме lr — сменить сторону L/R, в balance/width — сброс панорамы этой дорожки
            if z < 8 && v & 0x0F == 4 && inPanAssign() {
                if press {
                    if panMode == .lr { lrRight.toggle(); log("lr: сторона \(lrRight ? "R" : "L")"); showAssign() }
                    else { centerPan(map(z)) }
                }
                return
            }
            // кнопка Pan, когда ноби уже на панораме: Pro Tools держим на L, сторону помнит мост
            if z == 0x0B && v & 0x0F == 2 && inPanAssign() {
                if press && panMode == .lr { lrRight.toggle(); log("lr: сторона \(lrRight ? "R" : "L")"); showAssign() }
                return
            }
            // отпускание уходит туда же, куда ушло нажатие (выделение могло смениться между ними)
            var target = z < 8 ? map(z) : z
            let key = z * 8 + Int(v & 0x0F)
            if press { pressedTo[key] = target } else if let t = pressedTo.removeValue(forKey: key) { target = t }
            toPT([[0xB0, 0x0F, UInt8(target)], msg]); return
        case 0x00...0x07: toPT([[0xB0, UInt8(map(cc)), v]]); return
        case 0x20...0x27: toPT([[0xB0, UInt8(0x20 + map(cc - 0x20)), v]]); return
        case 0x40...0x47:
            let n = map(cc - 0x40)
            if turnPan(n, v) { return }
            toPT([[0xB0, UInt8(0x40 + n), v]]); return
        default: break
        }
    }
    toPT([msg])
}

func connectIcon() {
    var s: MIDIEndpointRef = 0, d: MIDIEndpointRef = 0
    for i in 0..<MIDIGetNumberOfSources() where epName(MIDIGetSource(i)) == ICON { s = MIDIGetSource(i) }
    for i in 0..<MIDIGetNumberOfDestinations() where epName(MIDIGetDestination(i)) == ICON { d = MIDIGetDestination(i) }
    if s != iconSrc {
        if iconSrc != 0 { MIDIPortDisconnectSource(inPort, iconSrc) }
        if s != 0 { MIDIPortConnectSource(inPort, s, nil) }
    }
    if (s != 0) != (iconSrc != 0) { log(s != 0 ? "iCON подключён" : "iCON отключён — жду") }
    iconSrc = s; iconDst = d
}

MIDIClientCreateWithBlock("P1 HUI Bridge" as CFString, &client) { n in
    if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { connectIcon() } }
}
MIDISourceCreate(client, VNAME as CFString, &vSrc)
// Постоянные ID — чтобы Pro Tools узнавал порт после перезапуска моста (ID взяты с первого запуска,
// под ними порт уже прописан в Pro Tools: Peripherals и MIDI Input Devices).
let SRC_ID: Int32 = 218756744, DST_ID: Int32 = 1718127272

// Тестовый вход: всё, что приходит в «P1 HUI Bridge TEST», обрабатывается как будто от контроллера.
var vTest = MIDIEndpointRef()
let testParser = Parser()
// Важно: packet list живёт только внутри блока, поэтому копируем байты до async.
func copyList(_ lp: UnsafePointer<MIDIPacketList>) -> [[UInt8]] {
    lp.unsafeSequence().map { Array($0.bytes()) }
}
MIDIDestinationCreateWithBlock(client, VNAME as CFString, &vDst) { lp, _ in
    let c = copyList(lp)
    DispatchQueue.main.async { for x in c { ptParser.feed(x, fromPT) } }
}
MIDISourceCreate(client, "P1 HUI Bridge MON" as CFString, &vMon)
MIDIObjectSetIntegerProperty(vSrc, kMIDIPropertyUniqueID, SRC_ID)
MIDIObjectSetIntegerProperty(vDst, kMIDIPropertyUniqueID, DST_ID)
MIDIDestinationCreateWithBlock(client, "P1 HUI Bridge TEST" as CFString, &vTest) { lp, _ in
    let c = copyList(lp)
    DispatchQueue.main.async { for x in c {
        if verbose { log("TEST   \(hex(x))") }
        if x == [0xF0, 0x7D, 0x01, 0xF7] { toPT(panToggle); continue }   // служебное: Pan напрямую в Pro Tools
        testParser.feed(x, fromIcon)
    } }
}
MIDIInputPortCreateWithBlock(client, "icon-in" as CFString, &inPort) { lp, _ in
    let c = copyList(lp)
    DispatchQueue.main.async { for x in c { iconParser.feed(x, fromIcon) } }
}
MIDIOutputPortCreate(client, "icon-out" as CFString, &outPort)
connectIcon()
log("huibridge запущен: «\(VNAME)» <-> «\(ICON)», режим панорамы: \(panMode.rawValue)")
RunLoop.main.run()
