// huibridge (держатель порта) — постоянный HUI-порт для Pro Tools + перезапуск логики (huicore).
//
// Pro Tools не переподключается к виртуальному MIDI-порту, если процесс, создавший его, перезапустился
// (нужно Setup → Peripherals → OK). Поэтому порт «P1 HUI Bridge» держит этот маленький процесс, который
// почти никогда не перезапускается, а вся логика живёт в huicore:
//   Pro Tools → «P1 HUI Bridge» (dst) → [этот процесс] → «P1 HUI Link PT» (src) → huicore
//   huicore → «P1 HUI Link Core» (dst) → [этот процесс] → «P1 HUI Bridge» (src) → Pro Tools
// Ping Pro Tools (90 00 00) отвечает сам (90 00 7F) — связь с Pro Tools не рвётся, даже пока huicore перезапускается;
// сам ping дальше передаёт huicore (по нему тот понимает, что Pro Tools на связи), ответы huicore на ping отбрасывает.
// huicore запускается как дочерний процесс; упал — перезапуск через 1 с; пересобран (изменился файл) — перезапуск.
import CoreMIDI
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let HERE = (CommandLine.arguments[0] as NSString).deletingLastPathComponent
let CORE = HERE + "/huicore"
func ts() -> String { let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"; return f.string(from: Date()) }
func log(_ s: String) { print("\(ts()) [порт] \(s)") }

var client = MIDIClientRef()
var ptSrc = MIDIEndpointRef(), ptDst = MIDIEndpointRef()          // для Pro Tools
var linkPT = MIDIEndpointRef(), linkCore = MIDIEndpointRef()      // для huicore
let SRC_ID: Int32 = 218756744, DST_ID: Int32 = 1718127272          // как у прежнего моста — Pro Tools их уже знает

func forward(_ lp: UnsafePointer<MIDIPacketList>, to ep: MIDIEndpointRef) { MIDIReceived(ep, lp) }
func send(_ bytes: [UInt8], to ep: MIDIEndpointRef) {
    let size = 1024 + bytes.count
    let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8); defer { raw.deallocate() }
    let l = raw.assumingMemoryBound(to: MIDIPacketList.self)
    let k = MIDIPacketListInit(l); MIDIPacketListAdd(l, size, k, 0, bytes.count, bytes); MIDIReceived(ep, l)
}

MIDIClientCreateWithBlock("P1 HUI Port" as CFString, &client) { _ in }
MIDISourceCreate(client, "P1 HUI Bridge" as CFString, &ptSrc)
MIDIDestinationCreateWithBlock(client, "P1 HUI Bridge" as CFString, &ptDst) { lp, _ in
    // ping отвечаем сразу; всё остальное (и сам ping) — в huicore
    for p in lp.unsafeSequence() {
        let b = Array(p.bytes())
        if b.count >= 3 { for i in 0...(b.count - 3) where b[i] == 0x90 && b[i + 1] == 0x00 && b[i + 2] == 0x00 { send([0x90, 0x00, 0x7F], to: ptSrc) } }
    }
    forward(lp, to: linkPT)
}
MIDIObjectSetIntegerProperty(ptSrc, kMIDIPropertyUniqueID, SRC_ID)
MIDIObjectSetIntegerProperty(ptDst, kMIDIPropertyUniqueID, DST_ID)
MIDISourceCreate(client, "P1 HUI Link PT" as CFString, &linkPT)
MIDIDestinationCreateWithBlock(client, "P1 HUI Link Core" as CFString, &linkCore) { lp, _ in
    // ответы huicore на ping не нужны (уже ответили) — выкидываем пакеты, состоящие только из 90 00 7F
    for p in lp.unsafeSequence() {
        let b = Array(p.bytes())
        if b == [0x90, 0x00, 0x7F] { continue }
        send(b, to: ptSrc)
    }
}

// ---------- huicore ----------
var core: Process?
var coreMtime: Date? = nil
func mtime() -> Date? { (try? FileManager.default.attributesOfItem(atPath: CORE))?[.modificationDate] as? Date }
func startCore() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: CORE)
    p.arguments = Array(CommandLine.arguments.dropFirst())
    p.terminationHandler = { pr in
        DispatchQueue.main.async {
            log("huicore завершился (код \(pr.terminationStatus)) — перезапуск через 1 с")
            core = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if core == nil { startCore() } }
        }
    }
    do { try p.run(); core = p; coreMtime = mtime(); log("huicore запущен (pid \(p.processIdentifier))") }
    catch { log("не запустить huicore: \(error) — повтор через 3 с"); DispatchQueue.main.asyncAfter(deadline: .now() + 3) { startCore() } }
}
// пересобрали huicore — перезапустить (Pro Tools связь не теряет)
Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
    if let m = mtime(), let c = coreMtime, m > c, let p = core {
        log("huicore обновлён — перезапуск")
        coreMtime = m
        p.terminate()
    }
}
signal(SIGTERM) { _ in core?.terminate(); exit(0) }
log("держатель порта запущен: «P1 HUI Bridge» ⇄ huicore")
startCore()
RunLoop.main.run()
