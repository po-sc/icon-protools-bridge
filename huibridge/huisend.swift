// huisend — отправить байты в «P1 HUI Bridge TEST» (как будто от контроллера).
//   huisend "B0 40 41" "B0 40 41" ...   — каждый аргумент отдельным сообщением, 30 мс между ними
import CoreMIDI
import Foundation

func nm(_ r: MIDIEndpointRef) -> String {
    var cf: Unmanaged<CFString>?; MIDIObjectGetStringProperty(r, kMIDIPropertyDisplayName, &cf)
    return (cf?.takeRetainedValue() as String?) ?? "?"
}
var client = MIDIClientRef(); MIDIClientCreate("huisend" as CFString, nil, nil, &client)
var out = MIDIPortRef(); MIDIOutputPortCreate(client, "o" as CFString, &out)
var dst: MIDIEndpointRef = 0
for i in 0..<MIDIGetNumberOfDestinations() where nm(MIDIGetDestination(i)) == "P1 HUI Bridge TEST" { dst = MIDIGetDestination(i) }
guard dst != 0 else { print("нет «P1 HUI Bridge TEST»"); exit(1) }
for arg in CommandLine.arguments.dropFirst() {
    let bytes = arg.split(separator: " ").compactMap { UInt8($0, radix: 16) }
    var list = MIDIPacketList(); let pk = MIDIPacketListInit(&list)
    MIDIPacketListAdd(&list, 1024, pk, 0, bytes.count, bytes)
    MIDISend(out, dst, &list)
    usleep(30_000)
}
usleep(100_000)
