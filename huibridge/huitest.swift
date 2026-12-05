// huitest — отправить сообщения в «P1 HUI Bridge TEST» и записать, что мост отправил контроллеру («… MON»).
//   huitest <сек> "B0 40 41" ...   → печатает строки hex, полученные за <сек>
import CoreMIDI
import Foundation
func nm(_ r: MIDIEndpointRef) -> String {
    var cf: Unmanaged<CFString>?; MIDIObjectGetStringProperty(r, kMIDIPropertyDisplayName, &cf)
    return (cf?.takeRetainedValue() as String?) ?? "?"
}
setvbuf(stdout, nil, _IOLBF, 0)
let a = CommandLine.arguments
let secs = Double(a.count > 1 ? a[1] : "0.5") ?? 0.5
var client = MIDIClientRef(); MIDIClientCreate("huitest" as CFString, nil, nil, &client)
var src: MIDIEndpointRef = 0, dst: MIDIEndpointRef = 0
for i in 0..<MIDIGetNumberOfSources() where nm(MIDIGetSource(i)) == "P1 HUI Bridge MON" { src = MIDIGetSource(i) }
for i in 0..<MIDIGetNumberOfDestinations() where nm(MIDIGetDestination(i)) == "P1 HUI Bridge TEST" { dst = MIDIGetDestination(i) }
guard src != 0, dst != 0 else { print("нет портов моста"); exit(1) }
var inP = MIDIPortRef()
MIDIInputPortCreateWithBlock(client, "i" as CFString, &inP) { lp, _ in
    for pk in lp.unsafeSequence() { print(Array(pk.bytes()).map { String(format: "%02X", $0) }.joined(separator: " ")) }
}
MIDIPortConnectSource(inP, src, nil)
var out = MIDIPortRef(); MIDIOutputPortCreate(client, "o" as CFString, &out)
for arg in a.dropFirst(2) {
    let b = arg.split(separator: " ").compactMap { UInt8($0, radix: 16) }
    var list = MIDIPacketList(); let pk = MIDIPacketListInit(&list)
    MIDIPacketListAdd(&list, 1024, pk, 0, b.count, b); MIDISend(out, dst, &list); usleep(useconds_t(ProcessInfo.processInfo.environment["GAP_US"].flatMap { UInt32($0) } ?? 30_000))
}
DispatchQueue.main.asyncAfter(deadline: .now() + secs) { exit(0) }
RunLoop.main.run()
