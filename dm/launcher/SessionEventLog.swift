// A game's session events (docs/frontends.md, Session events): Cartridge starts each game with DM_EVENTS pointing at <Application Support>/nxnative/<title ID>/events.ndjson
// (Library.play), and reads the lines added since it started the game (the host runs as the launcher's child, so the lines carry another pid) when it ends: play time counts from its start event (after the settings, macOS's check of a new build and the
// modules' load), and the end event says how it ended (quit, crash with its signal or exit code, GPU lost, boot failed). Apart from Library.swift so the test
// (tests/events_check.swift) compiles it alone. Readers ignore unknown fields and lines (schema 1 grows only by optional fields).
import Foundation

struct SessionEventLog {
    struct End: Equatable {
        var outcome: String          // quit, crash, gpu_lost, boot_failed
        var signal: Int? = nil
        var exitCode: Int? = nil
    }
    var start: Date?
    var end: End?

    /// The log is started again when it grows past this, before a start (one session's lines are a few hundred bytes)
    static let maxBytes = 256 * 1024

    /// The start and end events among the NDJSON lines in text (of process pid only, when given); the last of each wins
    static func read(_ text: String, pid: Int32? = nil) -> SessionEventLog {
        var log = SessionEventLog()
        for line in text.split(whereSeparator: \.isNewline) {
            guard let d = line.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  (o["schema"] as? Int) == 1, pid == nil || (o["pid"] as? Int).map(Int32.init) == pid, let ev = o["ev"] as? String else { continue }
            let t = (o["t"] as? Double).map { Date(timeIntervalSince1970: $0) }
            switch ev {
            case "start": log.start = t
            case "end": if let out = o["outcome"] as? String { log.end = End(outcome: out, signal: o["sig"] as? Int, exitCode: o["exit_code"] as? Int) }
            default: continue
            }
        }
        return log
    }

    /// The lines added to the file at url after offset bytes (what one start of the game wrote)
    static func read(_ url: URL, after offset: UInt64) -> SessionEventLog {
        guard let h = try? FileHandle(forReadingFrom: url) else { return SessionEventLog() }
        defer { try? h.close() }
        try? h.seek(toOffset: offset)
        guard let d = try? h.readToEnd(), let t = String(data: d, encoding: .utf8) else { return SessionEventLog() }
        return read(t)
    }

    /// What to tell the player about an end that was not a quit; nil for a quit or no end event
    static func message(_ e: End?) -> String? {
        guard let e, e.outcome != "quit" else { return nil }
        switch e.outcome {
        case "boot_failed": return "The game could not start. Its log says why."
        case "gpu_lost": return "macOS stopped running the game's GPU work."
        default:
            if e.exitCode == 42 { return "The game stopped itself on an error of its own." }
            if e.exitCode == 86 { return "The game used more memory than this Mac could give it and was stopped." }
            if e.exitCode == 87 { return "The drive is nearly full: the game stopped before it ran out of space." }
            if let s = e.signal { return "The game crashed (signal \(s))." }
            if let c = e.exitCode { return "The game stopped with an error (code \(c))." }
            return "The game crashed."
        }
    }
}
