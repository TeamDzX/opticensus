import Foundation

/// Suggested answers. Two sources, both optional and neither ever decides:
///
/// - **The rules** below, which only repeat what the owner has already said:
///   an item that plainly belongs with something allowed or refused, or an
///   allowance that is ending on an item that has not changed.
/// - **An assistant** the owner names (`suggest --ask COMMAND`). It is handed
///   what the register holds about each undecided item (names, paths,
///   versions; never a key, a prompt or a file) and answers allow, deny or
///   unsure with a reason. Or an assistant records one itself with
///   `suggest ITEM allow --reason ... --by NAME`.
public enum Suggest {
    public static let rulesName = "\(Product.name) rules"

    // MARK: the rules

    /// A suggestion for every item that needs a person and has none that
    /// still applies. Returns the events to record.
    public static func applyRules(register: inout Register, now: Date) -> [Event] {
        var events: [Event] = []
        for item in register.sorted() where needsOne(item, now: now) {
            guard let s = rule(for: item, in: register, now: now) else { continue }
            events += record(s, on: item.key, register: &register, now: now)
        }
        return events
    }

    static func needsOne(_ item: Item, now: Date) -> Bool {
        let st = item.status(now: now)
        return item.present && (st == .needsDecision || st == .unexpected) && item.currentSuggestion(now: now) == nil
    }

    /// The same program under another heading ("Ollama" the app, "ollama"
    /// the running program, its port): letters and digits only.
    static func family(_ item: Item) -> Set<String> {
        func norm(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        var names: Set<String> = [norm(item.name)]
        if let tool = item.tool { names.insert(norm(tool)) }
        names.remove("")
        return names
    }

    static func sameName(_ a: Item, _ b: Item) -> Bool {
        func norm(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        return norm(a.name) == norm(b.name)
    }

    static func rule(for item: Item, in register: Register, now: Date) -> Suggestion? {
        func make(_ state: Verdict.State, _ reason: String, until: Date? = nil) -> Suggestion {
            Suggestion(state: state, until: until, by: rulesName, reason: reason, at: now, fingerprint: item.fingerprint)
        }
        // Refused and here again: the owner has already answered.
        if let v = item.verdict, v.state == .denied { return nil }

        // An allowance that has ended, or is about to, on an item that is the same as when it was allowed.
        if let v = item.verdict, v.state == .allowed, let until = v.until, !item.changedSinceVerdict, !item.exposed {
            let length = max(until.timeIntervalSince(v.at), 30 * 86_400)
            return make(.allowed, "unchanged since \(v.by) allowed it on \(Format.day(v.at))",
                        until: now.addingTimeInterval(length))
        }
        // Changed since it was allowed: that is exactly what wants a look.
        if item.verdict != nil { return nil }

        let mine = family(item)
        let relatives = register.items.values.filter { other in
            other.key != item.key && other.verdict != nil && !other.changedSinceVerdict
                && !family(other).isDisjoint(with: mine)
        }.sorted { a, b in
            // The one with the same name first (the app, not a job that merely runs it); then the newest decision.
            let an = sameName(a, item), bn = sameName(b, item)
            if an != bn { return an }
            return (a.verdict!.at, a.key) > (b.verdict!.at, b.key)
        }

        if let refused = relatives.first(where: { $0.verdict!.state == .denied }) {
            return make(.denied, "it belongs with \(refused.name) (\(refused.kind.label)), refused by \(refused.verdict!.by) on \(Format.day(refused.verdict!.at))")
        }
        // Listening beyond this Mac is never waved through on precedent.
        if item.exposed { return nil }
        if let allowed = relatives.first(where: { r in
            r.verdict!.state == .allowed && (r.verdict!.until.map { $0 > now } ?? true)
        }) {
            return make(.allowed, "it belongs with \(allowed.name) (\(allowed.kind.label)), allowed by \(allowed.verdict!.by) on \(Format.day(allowed.verdict!.at))",
                        until: allowed.verdict!.until)
        }
        return nil
    }

    // MARK: recording

    public static func record(_ s: Suggestion, on key: String, register: inout Register, now: Date) -> [Event] {
        guard var item = register.items[key] else { return [] }
        if let old = item.suggestion, old.state == s.state, old.until == s.until, old.reason == s.reason,
           old.by == s.by, old.fingerprint == s.fingerprint { return [] }
        item.suggestion = s
        register.items[key] = item
        return [Event(at: now, type: .suggested, key: key, kind: item.kind, name: item.name, note: line(s))]
    }

    /// Take each suggestion as it was made: the person's decision, with the
    /// suggestion's reason on the record. Items with no current suggestion are skipped.
    public static func accept(keys: [String], by: String, register: inout Register, now: Date) -> [Event] {
        var events: [Event] = []
        for key in keys {
            guard let s = register.items[key]?.currentSuggestion(now: now) else { continue }
            events += Engine.decide(s.state, keys: [key], until: s.until, by: by,
                                    reason: "As suggested by \(s.by)" + (s.reason.isEmpty ? "" : ": \(s.reason)"),
                                    now: now, register: &register)
        }
        return events
    }

    public static func clear(keys: [String], register: inout Register) {
        for key in keys { register.items[key]?.suggestion = nil }
    }

    /// "allow, by OptiCensus rules: it belongs with Ollama (app), allowed by alex on 2 Dec 2026"
    public static func line(_ s: Suggestion) -> String {
        var text = s.state == .allowed ? "allow" : "refuse"
        if let until = s.until, s.state == .allowed { text += " until \(Format.day(until))" }
        text += ", by \(s.by)"
        if !s.reason.isEmpty { text += ": \(s.reason)" }
        return text
    }

    /// The line WorkFlow reads on a decision card (6.2); an older WorkFlow
    /// shows it as text. "Suggested by Claude: allow until 2027-03-31 — a trial".
    public static func cardLine(_ s: Suggestion) -> String {
        var text = "Suggested by \(s.by): "
        if s.state == .denied {
            text += "refuse"
        } else if let until = s.until {
            text += "allow until \(WorkFlow.day(until))"
        } else {
            text += "allow"
        }
        // One line, and no second dash for the reader to split on.
        let reason = s.reason.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: " — ", with: ", ")
            .trimmingCharacters(in: .whitespaces)
        if !reason.isEmpty { text += " — " + reason }
        return text
    }

    // MARK: an assistant

    /// The command to ask, kept as `suggester.json` in the store.
    public struct Asker: Codable {
        public var command: String
        public var name: String
        public init(command: String, name: String) { self.command = command; self.name = name }

        static func file(_ store: Store) -> URL { store.dir.appendingPathComponent("suggester.json") }
        public static func load(_ store: Store) -> Asker? {
            (try? Data(contentsOf: file(store))).flatMap { try? Store.decoder.decode(Asker.self, from: $0) }
        }
        public func save(_ store: Store) throws {
            try FileManager.default.createDirectory(at: store.dir, withIntermediateDirectories: true)
            try Store.encoder.encode(self).write(to: Self.file(store), options: .atomic)
        }
        public static func remove(_ store: Store) { try? FileManager.default.removeItem(at: file(store)) }
    }

    /// What the assistant is sent: the question, then the items as JSON.
    public static func prompt(for items: [Item], register: Register, now: Date) -> String {
        struct Asked: Encodable { var id, kind, name: String; var tool: String?; var why: String; var detail: [String: String]; var openToNetwork: Bool }
        struct Decided: Encodable { var kind, name, decision, by, reason: String }
        let asked = items.map { Asked(id: $0.id, kind: $0.kind.label, name: $0.name, tool: $0.tool, why: $0.why(now: now),
                                      detail: $0.detail, openToNetwork: $0.exposed) }
        let decided = register.sorted().compactMap { i -> Decided? in
            guard let v = i.verdict else { return nil }
            return Decided(kind: i.kind.label, name: i.name, decision: v.state == .allowed ? "allowed" : "refused", by: v.by, reason: v.reason)
        }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        func json<T: Encodable>(_ v: T) -> String { (try? e.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "[]" }
        return """
        \(Product.name) keeps a register of every AI on a Mac. The owner decides what is allowed; you only suggest.
        For each item under ITEMS, say whether you would allow or refuse it, or that you are unsure, with one short
        reason a non-specialist can check. Be cautious: anything open to the network, or that you do not recognise,
        is "unsure" or "deny", never "allow". DECIDED shows what the owner has already allowed and refused.

        Answer with JSON only, an array, one object per item:
        [{"id": "<the item's id>", "verdict": "allow" | "deny" | "unsure", "reason": "<one sentence>"}]

        ITEMS
        \(json(asked))

        DECIDED
        \(json(decided))
        """
    }

    public struct Answer: Equatable { public var id: String; public var state: Verdict.State?; public var reason: String }

    /// The JSON array in the assistant's reply, wherever it sits in the text.
    public static func parseAnswers(_ text: String) -> [Answer] {
        guard let open = text.firstIndex(of: "["), let close = text.lastIndex(of: "]"), open < close,
              let rows = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [[String: Any]] else { return [] }
        return rows.compactMap { r in
            guard let id = r["id"] as? String else { return nil }
            let reason = (r["reason"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch (r["verdict"] as? String ?? "").lowercased() {
            case "allow", "allowed": return Answer(id: id, state: .allowed, reason: reason)
            case "deny", "denied", "refuse", "refused": return Answer(id: id, state: .denied, reason: reason)
            case "unsure": return Answer(id: id, state: nil, reason: reason)
            default: return nil
            }
        }
    }

    public struct AskError: Error, CustomStringConvertible {
        public var description: String
    }

    /// Ask the assistant about every undecided item with no suggestion, and
    /// record what it says. An "unsure" records nothing.
    public static func ask(_ asker: Asker, register: inout Register, now: Date, timeout: TimeInterval = 120,
                           run: (String, String, TimeInterval) throws -> String = shell) throws -> [Event] {
        let items = register.sorted().filter { needsOne($0, now: now) }
        guard !items.isEmpty else { return [] }
        let reply = try run(asker.command, prompt(for: items, register: register, now: now), timeout)
        let answers = parseAnswers(reply)
        guard !answers.isEmpty else {
            throw AskError(description: "\(asker.name) answered, but not with the JSON asked for. Nothing recorded.")
        }
        var events: [Event] = []
        for a in answers {
            guard let state = a.state, let item = items.first(where: { $0.id == a.id }) else { continue }
            // An assistant may not wave through what is open to the network.
            if state == .allowed && item.exposed { continue }
            events += record(Suggestion(state: state, by: asker.name, reason: String(a.reason.prefix(200)), at: now,
                                        fingerprint: item.fingerprint), on: item.key, register: &register, now: now)
        }
        return events
    }

    /// Run a command with the prompt on its standard input; its output back.
    public static func shell(_ command: String, _ input: String, _ timeout: TimeInterval) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", command]
        let stdin = Pipe(), stdout = Pipe()
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = FileHandle.nullDevice
        try p.run()
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        // Fed from another thread: a prompt bigger than the pipe must not wait on a reader that has not started.
        DispatchQueue.global().async {
            stdin.fileHandleForWriting.write(Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        guard p.terminationStatus == 0 else {
            throw AskError(description: "`\(command)` ended with status \(p.terminationStatus)\(p.terminationReason == .uncaughtSignal ? " (stopped after \(Int(timeout)) s)" : "").")
        }
        return String(decoding: data, as: UTF8.self)
    }
}
