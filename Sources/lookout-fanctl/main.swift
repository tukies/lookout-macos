import Foundation
import LookoutCore

// Lookout's fan helper. Runs as root through a sudoers rule limited to this one path, so
// it accepts only these commands and checks every number against the fan's own limits:
//
//   lookout-fanctl status              fans as JSON (works without root)
//   lookout-fanctl set <fan> <rpm>     fix a fan's speed, within its minimum and maximum
//   lookout-fanctl auto [<fan>|all]    hand a fan, or all, back to macOS
//   lookout-fanctl keys [prefix]       list SMC keys (discovery)
//   lookout-fanctl version             Fans.helperVersion, so the app can tell it is outdated

func fail(_ msg: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(code)
}

let args = Array(CommandLine.arguments.dropFirst())
if args == ["version"] { print(Fans.helperVersion); exit(0) }
guard let smc = SMC() else { fail("Cannot open the SMC") }

switch args.first {
case "status", nil:
    let data = try JSONEncoder().encode(Fans.read(smc))
    print(String(decoding: data, as: UTF8.self))

case "set":
    guard args.count == 3, let i = Int(args[1]), (0..<16).contains(i),
          let rpm = Double(args[2]), rpm.isFinite else { fail("usage: lookout-fanctl set <fan> <rpm>", code: 2) }
    guard getuid() == 0 else { fail("needs root", code: 3) }
    do { try Fans.setManual(smc, fan: i, rpm: rpm.rounded()) } catch { fail("\(error)") }

case "auto":
    let which: Int?
    switch args.count {
    case 1: which = nil
    case 2 where args[1] == "all": which = nil
    case 2: guard let i = Int(args[1]), (0..<16).contains(i) else { fail("usage: lookout-fanctl auto [<fan>|all]", code: 2) }; which = i
    default: fail("usage: lookout-fanctl auto [<fan>|all]", code: 2)
    }
    guard getuid() == 0 else { fail("needs root", code: 3) }
    do { try Fans.setAuto(smc, fan: which) } catch { fail("\(error)") }

case "keys":
    let prefix = args.count > 1 ? args[1] : ""
    for k in smc.allKeys() where k.hasPrefix(prefix) {
        if let r = smc.readRaw(k) { print(k, "[\(r.type)]", r.bytes.map { String(format: "%02x", $0) }.joined(), smc.read(k).map { "\($0)" } ?? "") }
    }

default:
    fail("unknown command", code: 2)
}
