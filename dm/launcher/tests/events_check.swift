// Compiled with ../SessionEventLog.swift by test_events.py: reading a game's session events (docs/frontends.md, Session events) and the messages Cartridge shows
import Foundation

nonisolated(unsafe) var fails = 0, checks = 0
func check(_ c: Bool, _ what: String) { checks += 1; if !c { fails += 1; print("FAIL \(what)") } }

@main
enum EventsCheck {
    static func main() {
        let a = """
        {"schema":1,"ev":"start","t":1000.5,"pid":11,"title_id":"0400486024DEC000"}
        {"schema":1,"ev":"end","t":1600.25,"pid":11,"outcome":"quit"}
        """
        var l = SessionEventLog.read(a)
        check(l.start == Date(timeIntervalSince1970: 1000.5), "start time, milliseconds kept")
        check(l.end == .init(outcome: "quit"), "a quit")
        check(SessionEventLog.message(l.end) == nil, "a quit says nothing")
        check(SessionEventLog.read(a, pid: 12).start == nil, "another pid's lines are left out when one is given")

        let b = a + "\n" + """
        not json
        {"schema":2,"ev":"end","pid":12,"outcome":"crash"}
        {"schema":1,"ev":"start","t":2000,"pid":12,"future_field":[1,2]}
        {"schema":1,"ev":"end","t":2001,"pid":12,"outcome":"crash","sig":11}
        """
        l = SessionEventLog.read(b)
        check(l.start == Date(timeIntervalSince1970: 2000), "the last start wins; unknown fields and other schemas ignored")
        check(l.end == .init(outcome: "crash", signal: 11), "a crash with its signal")
        check(SessionEventLog.message(l.end) == "The game crashed (signal 11).", "the signal is named")
        check(SessionEventLog.message(.init(outcome: "crash", exitCode: 86))?.contains("memory") == true, "86: the memory watchdog")
        check(SessionEventLog.message(.init(outcome: "crash", exitCode: 87))?.contains("nearly full") == true, "87: the drive")
        check(SessionEventLog.message(.init(outcome: "crash", exitCode: 42))?.contains("error of its own") == true, "42: svcBreak")
        check(SessionEventLog.message(.init(outcome: "boot_failed"))?.contains("could not start") == true, "boot failed")
        check(SessionEventLog.message(.init(outcome: "gpu_lost"))?.contains("GPU") == true, "GPU lost")
        check(SessionEventLog.message(nil) == nil, "no end event: nothing")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("events_check-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("events.ndjson")
        try? (a + "\n").write(to: f, atomically: true, encoding: .utf8)
        let offset = (try? FileManager.default.attributesOfItem(atPath: f.path))?[.size] as? UInt64 ?? 0
        let h = try? FileHandle(forWritingTo: f); _ = try? h?.seekToEnd()
        try? h?.write(contentsOf: Data("{\"schema\":1,\"ev\":\"start\",\"t\":3000,\"pid\":13}\n{\"schema\":1,\"ev\":\"end\",\"t\":3005,\"pid\":13,\"outcome\":\"gpu_lost\"}\n".utf8)); try? h?.close()
        l = SessionEventLog.read(f, after: offset)
        check(l.start == Date(timeIntervalSince1970: 3000) && l.end?.outcome == "gpu_lost", "only the lines after the offset: this start's")
        check(SessionEventLog.read(dir.appendingPathComponent("none"), after: 0).start == nil, "a missing file reads as nothing")
        try? FileManager.default.removeItem(at: dir)
        print("events_check: \(checks) checks, \(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
