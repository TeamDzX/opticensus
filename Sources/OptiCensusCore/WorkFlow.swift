import Foundation

/// WorkFlow as the console: every item that needs a person becomes a task in
/// an "OptiCensus" project, and the person answers on the task, on the Mac or
/// the phone. Each task carries two WorkFlow proposal cards, Allow and
/// Refuse: Apply on one is the decision, and closes the task. A reply that
/// starts with "allow" or "deny" works too.
///
/// Around that: a one-time setup (the project and two smart lists), urgent
/// items in My Day, a review task before a time-limited allowance ends, the
/// register kept as a versioned document in the project, and a team mode in
/// which several Macs file into one shared project, each task naming its Mac.
///
/// It talks to WorkFlow only through the app's Agent Bridge folder: command
/// files into `inbox/`, receipts from `outbox/`, and the app's own
/// `snapshot.json` for the replies. WorkFlow needs no change and must be
/// running for anything to land; until then commands simply wait.
public enum WorkFlow {
    public static let agentName = "OptiCensus"
    public static let tag = "OptiCensus"
    /// WorkFlow drops a proposal card after seven days; a fresh pair goes up then.
    static let cardLifetime: TimeInterval = 7 * 86_400
    static let appliedPrefix = "✓ Applied "
    /// WorkFlow 6.1's decision card: one card, Allow / Allow until / Refuse.
    static let decidedPrefix = "🗳 Decided "
    /// A review task appears this long before a time-limited allowance ends.
    static let reviewAhead: TimeInterval = 7 * 86_400
    static let smartLists = ["OptiCensus: needs a decision", "OptiCensus: unexpected"]

    /// What this Mac remembers about the link, kept as `workflow.json` in the store.
    public struct Link: Codable {
        public struct Task: Codable {
            public var taskID: String
            public var fingerprint: String
            public var verdictAt: Date?
            public var openedAt: Date
            public var closed = false
            public var seenComments: [String] = []
            /// Proposal code -> "allow" or "deny", for the cards on this task.
            public var cards: [String: String]?
            public var cardsAt: Date?
            /// When the suggestion on the current card was made (nil: the card has none).
            public var cardSuggestionAt: Date?
        }
        public var bridge: String
        public var project = WorkFlow.agentName
        public var tasks: [String: Task] = [:]       // item key -> its task
        public var pending: [String: String] = [:]   // command id -> item key, until the receipt names the task
        public var pendingCards: [String: String]?   // command id -> "allow|key" or "deny|key", until the receipt gives the code
        public var connectedAt: Date
        /// The Mac's name, shown on every task in team mode.
        public var machine: String?
        /// Several Macs file into one (shared) project.
        public var team: Bool?
        public var setupDone: Bool?
        /// Item key -> the allowance end date a review task was sent for.
        public var reviewed: [String: Date]?
        /// The register document: off when false; what was last filed; the command that made it.
        public var registerDoc: Bool?
        public var registerHash: String?
        public var registerDocCreated: Bool?
        public var pendingDoc: String?
        /// Set when WorkFlow turned down `ask_decision` (older than 6.1): use the two cards.
        public var noDecisionCards: Bool?

        public var isTeam: Bool { team == true }
        public var registerDocName: String {
            "\(Product.name) AI register" + (isTeam ? " (\(machine ?? "this Mac"))" : "") + ".csv"
        }

        public init(bridge: String, connectedAt: Date) {
            self.bridge = bridge; self.connectedAt = connectedAt
        }

        static func file(_ store: Store) -> URL { store.dir.appendingPathComponent("workflow.json") }

        public static func load(_ store: Store) -> Link? {
            guard let d = try? Data(contentsOf: file(store)) else { return nil }
            return try? Store.decoder.decode(Link.self, from: d)
        }

        public func save(_ store: Store) throws {
            try FileManager.default.createDirectory(at: store.dir, withIntermediateDirectories: true)
            try Store.encoder.encode(self).write(to: Self.file(store), options: .atomic)
        }

        public static func remove(_ store: Store) throws {
            try FileManager.default.removeItem(at: file(store))
        }
    }

    public struct Outcome {
        public var created = 0, carded = 0, commented = 0, closed = 0, waiting = 0, reviews = 0, flagged = 0
        public var setUp = false, registerFiled = false, decisionCards = false
        public var decisions: [Event] = []
        public var problems: [String] = []

        public var summary: String {
            var parts: [String] = []
            if setUp { parts.append("project and smart lists set up") }
            if created > 0 { parts.append("\(created) task\(created == 1 ? "" : "s") sent" + (reviews > 0 ? " (\(reviews) to review an allowance)" : "")) }
            if flagged > 0 { parts.append("\(flagged) put in My Day") }
            if registerFiled { parts.append("register document updated") }
            if carded > 0 { parts.append((decisionCards ? "decision cards" : "Allow and Refuse cards") + " on \(carded) task\(carded == 1 ? "" : "s")") }
            if !decisions.isEmpty { parts.append("\(decisions.count) decision\(decisions.count == 1 ? "" : "s") taken from WorkFlow") }
            if commented > 0 { parts.append("\(commented) comment\(commented == 1 ? "" : "s") posted") }
            if closed > 0 { parts.append("\(closed) task\(closed == 1 ? "" : "s") closed") }
            if waiting > 0 { parts.append("\(waiting) waiting for WorkFlow to pick up") }
            let head = "WorkFlow: " + (parts.isEmpty ? "nothing to send" : parts.joined(separator: ", "))
            return ([head] + problems.map { "  " + $0 }).joined(separator: "\n")
        }
    }

    // MARK: finding the bridge

    /// The folder WorkFlow was told to use for its Agent Bridge: given, from
    /// WF_BRIDGE, or from the file WorkFlow's own command-line tool keeps.
    public static func findBridge(given: String?, home: String = NSHomeDirectory()) -> URL? {
        var candidates: [String] = []
        if let given { candidates.append(given) }
        if let env = ProcessInfo.processInfo.environment["WF_BRIDGE"], !env.isEmpty { candidates.append(env) }
        if let d = try? Data(contentsOf: URL(fileURLWithPath: home + "/.workflow-companion/bridge-root.json")),
           let root = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["root"] as? String {
            candidates.append(root)
        }
        for c in candidates {
            let url = URL(fileURLWithPath: (c as NSString).expandingTildeInPath)
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("inbox").path) { return url }
        }
        return nil
    }

    /// This Mac's name as people know it ("Alex's MacBook Pro").
    public static func machineName() -> String {
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }

    /// When linked, hand the person's replies in and the new items out, and
    /// save both. Decisions taken from WorkFlow are saved with the register.
    public static func syncIfLinked(store: Store, register: inout Register, events: [Event], now: Date) throws -> Outcome? {
        guard var link = Link.load(store) else { return nil }
        let outcome = sync(link: &link, register: &register, events: events, now: now)
        try link.save(store)
        try store.save(register, appending: outcome.decisions)
        return outcome
    }

    static func day(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    // MARK: the sync

    /// Read the person's replies, record their decisions, and send what is
    /// new. `events` are the ones the scan that just ran produced.
    public static func sync(link: inout Link, register: inout Register, events: [Event], now: Date) -> Outcome {
        var out = Outcome()
        let bridge = URL(fileURLWithPath: link.bridge)
        let inbox = bridge.appendingPathComponent("inbox"), outbox = bridge.appendingPathComponent("outbox")
        guard FileManager.default.fileExists(atPath: inbox.path) else {
            out.problems.append("No Agent Bridge at \(link.bridge). Turn it on in WorkFlow → Settings → Agent Bridge, then run `\(Product.command) workflow connect`.")
            return out
        }

        // Names sort in the order sent, so WorkFlow applies them in that order.
        let batch = Int(Date().timeIntervalSince1970 * 1000)
        var sequence = 0
        func send(_ op: String, _ fields: [String: Any]) -> String {
            sequence += 1
            let id = "opticensus-\(batch)-\(String(format: "%04d", sequence))-\(UUID().uuidString.prefix(4).lowercased())"
            var command = fields
            command["id"] = id; command["op"] = op; command["agentName"] = agentName
            if let d = try? JSONSerialization.data(withJSONObject: command, options: [.prettyPrinted, .sortedKeys]) {
                // Atomic: the app skips a half-written file, then calls it malformed.
                let tmp = inbox.appendingPathComponent(".\(id).tmp")
                try? d.write(to: tmp)
                try? FileManager.default.moveItem(at: tmp, to: inbox.appendingPathComponent("\(id).json"))
            }
            return id
        }

        // 1. Receipts for tasks sent earlier.
        for (commandID, key) in link.pending.sorted(by: { $0.key < $1.key }) {
            guard let d = try? Data(contentsOf: outbox.appendingPathComponent("\(commandID).json")),
                  let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            link.pending[commandID] = nil
            if r["status"] as? String == "applied", let taskID = r["taskID"] as? String, let item = register.items[key] {
                link.tasks[key] = Link.Task(taskID: taskID, fingerprint: item.fingerprint,
                                            verdictAt: item.verdict?.at, openedAt: now)
            } else {
                out.problems.append("WorkFlow did not take the task for \(register.items[key]?.name ?? key): \(r["message"] as? String ?? "no reason given")")
            }
        }
        for (commandID, tagged) in (link.pendingCards ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard let d = try? Data(contentsOf: outbox.appendingPathComponent("\(commandID).json")),
                  let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
            link.pendingCards?[commandID] = nil
            let parts = tagged.split(separator: "|", maxSplits: 1).map(String.init)
            if parts.first == "decision", r["status"] as? String == "rejected" {
                // An older WorkFlow: no decision cards. The two cards go up instead, next pass.
                link.noDecisionCards = true
                if parts.count == 2, var t = link.tasks[parts[1]] { t.cardsAt = nil; t.cards = nil; link.tasks[parts[1]] = t }
                continue
            }
            guard parts.count == 2, let code = r["proposal"] as? String, var t = link.tasks[parts[1]] else {
                if r["status"] as? String != "applied" {
                    out.problems.append("WorkFlow did not take a decision card: \(r["message"] as? String ?? "no reason given")")
                }
                continue
            }
            t.cards = (t.cards ?? [:]).merging([code: parts[0]]) { _, new in new }
            link.tasks[parts[1]] = t
        }
        if let docID = link.pendingDoc,
           let d = try? Data(contentsOf: outbox.appendingPathComponent("\(docID).json")),
           let r = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            link.pendingDoc = nil
            if r["status"] as? String != "applied" {
                // Not filed (or the document was deleted): file it afresh next time.
                link.registerDocCreated = false; link.registerHash = nil
                out.problems.append("WorkFlow did not take the register document: \(r["message"] as? String ?? "no reason given")")
            }
        }
        out.waiting = link.pending.count

        let snapshot = (try? Data(contentsOf: bridge.appendingPathComponent("snapshot.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }

        // 1b. Once: the project, and smart lists for what needs a decision and what is unexpected.
        if link.setupDone != true {
            let projects = ((snapshot?["projects"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
            if !projects.contains(where: { $0.caseInsensitiveCompare(link.project) == .orderedSame }) {
                _ = send("create_project", ["name": link.project, "colorHex": "#EB4034",
                                            "projectDescription": "Every AI on " + (link.isTeam ? "our Macs" : "this Mac")
                                                + " that needs a decision. Filed by \(Product.name); tap Apply on Allow or Refuse."])
            }
            _ = send("create_smart_list", ["name": smartLists[0], "colorHex": "#EB4034",
                                           "filters": ["project": link.project, "status": "To Do"]])
            _ = send("create_smart_list", ["name": smartLists[1], "colorHex": "#EB4034",
                                           "filters": ["project": link.project, "priority": "High"]])
            link.setupDone = true; out.setUp = true
        }

        // 2. The person's replies, from WorkFlow's snapshot.
        let tasks = Dictionary(((snapshot?["tasks"] as? [[String: Any]]) ?? []).compactMap { t in
            (t["id"] as? String).map { ($0, t) }
        }, uniquingKeysWith: { a, _ in a })

        for key in link.tasks.keys.sorted() {
            guard var t = link.tasks[key], !t.closed, let item = register.items[key] else { continue }
            guard snapshot != nil else { break }
            guard let task = tasks[t.taskID] else {
                // Deleted in WorkFlow: let it go; a change will open a new one.
                // Only a snapshot written well after the task was made can say
                // so: WorkFlow rewrites it a few seconds after each change.
                if let written = snapshotDate(snapshot?["generatedAt"]), written > t.openedAt.addingTimeInterval(30) {
                    t.closed = true; link.tasks[key] = t
                }
                continue
            }
            let comments = (task["comments"] as? [[String: Any]]) ?? []
            for c in comments {
                guard let cid = c["id"] as? String, !t.seenComments.contains(cid) else { continue }
                t.seenComments.append(cid)
                if (c["authorID"] as? String)?.hasPrefix("agent.") == true { continue }
                let text = c["text"] as? String ?? ""
                var fromCard = false
                var reply = parse(text)
                if let a = parseDecided(text), t.cards?[a.code] == "decision" {
                    reply = a.reply
                    fromCard = true
                } else if text.hasPrefix(appliedPrefix) {
                    let code = String(text.dropFirst(appliedPrefix.count).prefix { !$0.isWhitespace })
                    if let which = t.cards?[code] {
                        reply = Reply(state: which == "allow" ? .allowed : .denied, until: nil, reason: "")
                        fromCard = true
                    }
                }
                guard let reply else { continue }
                let author = (c["author"] as? String).flatMap { $0.isEmpty || $0 == "Me" ? nil : $0 } ?? NSUserName()
                let decided = Engine.decide(reply.state, keys: [key], until: reply.until, by: "\(author) in WorkFlow",
                                            reason: reply.reason, now: now, register: &register)
                out.decisions += decided
                var said = "Recorded: \(reply.state == .allowed ? "allowed" : "not allowed")"
                if let until = reply.until { said += " until \(Format.day(until))" }
                if !reply.reason.isEmpty { said += ". Reason: \(reply.reason)" }
                _ = send("add_comment", ["taskID": t.taskID, "text": said + "."])
                // Applying a card has already closed the task.
                if !fromCard { _ = send("complete_task", ["taskID": t.taskID, "text": said + "."]) }
                out.commented += 1; out.closed += 1
                t.closed = true; t.verdictAt = register.items[key]?.verdict?.at
                break
            }
            if !t.closed, task["status"] as? String == "Completed" {
                t.closed = true                     // closed without a decision: don't nag until it changes
            }
            // Decided on this Mac with the command line while the task was open.
            if !t.closed, let v = item.verdict, v.at > t.openedAt, item.status(now: now) != .needsDecision {
                let said = "Decided on this Mac by \(v.by): \(v.state == .allowed ? "allowed" : "not allowed")"
                    + (v.reason.isEmpty ? "." : ". Reason: \(v.reason).")
                _ = send("complete_task", ["taskID": t.taskID, "text": said])
                out.closed += 1
                t.closed = true; t.verdictAt = v.at
            }
            link.tasks[key] = t
        }

        // 2b. A decision card (WorkFlow 6.1), or Allow and Refuse cards, on every open task
        // that has none (or whose cards have lapsed).
        let useDecisionCards = link.noDecisionCards != true && supportsDecisionCards(bridge)
        let carding = Set((link.pendingCards ?? [:]).values.compactMap { $0.split(separator: "|", maxSplits: 1).last.map(String.init) })
        for key in link.tasks.keys.sorted() {
            guard var t = link.tasks[key], !t.closed, !carding.contains(key), let item = register.items[key] else { continue }
            let suggestion = item.currentSuggestion(now: now)
            // A suggestion made after the card went up earns a fresh card that carries it.
            let newSuggestion = useDecisionCards && suggestion != nil && suggestion?.at != t.cardSuggestionAt
            if let at = t.cardsAt, now.timeIntervalSince(at) < cardLifetime, !newSuggestion { continue }
            let onMac = link.isTeam ? " on \(link.machine ?? "this Mac")" : ""
            let reviewing = item.verdict?.state == .allowed && item.verdict?.until != nil
            if useDecisionCards {
                let question = reviewing ? "Keep allowing \(item.name)\(onMac)?" : "Allow \(item.name)\(onMac)?"
                var detail = item.why(now: now).prefix(1).uppercased() + item.why(now: now).dropFirst() + "."
                if let suggestion { detail += "\n" + Suggest.cardLine(suggestion) }
                let id = send("ask_decision", ["taskID": t.taskID, "text": question, "reason": detail])
                link.pendingCards = (link.pendingCards ?? [:]).merging([id: "decision|\(key)"]) { _, new in new }
                // Keep the codes of earlier cards: an answer on one of them still counts.
                t.cards = t.cards ?? [:]; t.cardsAt = now; t.cardSuggestionAt = suggestion?.at
                out.carded += 1; out.decisionCards = true
                link.tasks[key] = t
                continue
            }
            for (which, summary, reason) in [
                ("allow", reviewing ? "Keep allowing \(item.name)\(onMac)" : "Allow \(item.name)\(onMac)",
                 reviewing ? "Allowed with no end date. To set a new end date instead, reply \"allow until YYYY-MM-DD\"."
                           : "It stays on the allowed list. \(Product.name) asks again only if it changes."),
                ("deny", "Refuse \(item.name)\(onMac)", "It is marked not allowed, and flagged at every scan while it is still here."),
            ] {
                let id = send("propose", ["taskID": t.taskID, "text": summary, "reason": reason,
                                          "proposal": ["op": "complete_task", "text": "\(summary): decided in WorkFlow."]])
                link.pendingCards = (link.pendingCards ?? [:]).merging([id: "\(which)|\(key)"]) { _, new in new }
            }
            t.cards = [:]; t.cardsAt = now
            out.carded += 1
            link.tasks[key] = t
        }

        // 3. What happened in this scan, on the open task it concerns.
        for e in events where [.changed, .exposed, .back, .gone].contains(e.type) {
            guard let t = link.tasks[e.key], !t.closed else { continue }
            _ = send("add_comment", ["taskID": t.taskID, "text": "\(e.type.rawValue.capitalized): \(e.note)"])
            out.commented += 1
            // Open to the network, or refused and back: today's business.
            if e.type == .exposed || e.type == .back {
                _ = send("update_task", ["taskID": t.taskID, "priority": "High", "isInMyDay": true, "dueDate": day(now)])
                out.flagged += 1
            }
        }

        // 4. A task for everything that needs a person and has none open.
        let waitingKeys = Set(link.pending.values)
        for item in register.sorted() {
            let status = item.status(now: now)
            guard item.present, !waitingKeys.contains(item.key) else { continue }
            let open = link.tasks[item.key].map { !$0.closed } ?? false
            // A time-limited allowance about to end (or ended): one review task per end date.
            var review: Date?
            if let v = item.verdict, v.state == .allowed, let until = v.until,
               now >= until.addingTimeInterval(-reviewAhead), link.reviewed?[item.key] != until, !open,
               status == .allowed || status == .needsDecision {
                review = until
            }
            if review == nil {
                guard status == .needsDecision || status == .unexpected, !open else { continue }
                // Closed before: only a real change, or a decision since, reopens it.
                if let t = link.tasks[item.key], t.fingerprint == item.fingerprint && t.verdictAt == item.verdict?.at { continue }
            }
            let mac = link.isTeam ? link.machine ?? machineName() : nil
            var fields: [String: Any] = ["title": title(item, now: now, machine: mac), "project": link.project,
                                         "notes": notes(item, now: now, machine: mac), "tags": [tag] + (mac.map { [$0] } ?? [])]
            if let review {
                fields["title"] = "Review: \(item.name) (allowed until \(Format.day(review)))" + (mac.map { " · \($0)" } ?? "")
                fields["dueDate"] = day(review)
                link.reviewed = (link.reviewed ?? [:]).merging([item.key: review]) { _, new in new }
                out.reviews += 1
            }
            if status == .unexpected {
                fields["priority"] = "High"; fields["isInMyDay"] = true; fields["dueDate"] = day(now)
                out.flagged += 1
            }
            let id = send("create_task", fields)
            link.pending[id] = item.key
            link.tasks[item.key] = nil
            out.created += 1
        }
        out.waiting = link.pending.count - out.created
        if out.waiting < 0 { out.waiting = 0 }

        // 5. The register as a document in the project, a new version whenever a decision or an item changes.
        if link.registerDoc != false, link.pendingDoc == nil {
            let state = register.sorted().map { i in
                [i.key, i.status(now: now).rawValue, i.verdict?.state.rawValue ?? "", i.verdict?.until.map(Format.day) ?? "",
                 i.verdict?.reason ?? "", i.fingerprint, i.present ? "1" : "0",
                 i.currentSuggestion(now: now).map(Suggest.line) ?? ""].joined(separator: "|")
            }
            let hash = fingerprint(state)
            if hash != link.registerHash {
                let attachments = bridge.appendingPathComponent("attachments")
                try? FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
                let staged = "opticensus-register-\(batch).csv"
                if (try? Data(Report.csv(register, now: now).utf8).write(to: attachments.appendingPathComponent(staged))) != nil {
                    let name = link.registerDocName
                    if link.registerDocCreated == true {
                        link.pendingDoc = send("add_document_version", ["matchTitle": name, "fileName": staged, "displayName": name,
                                                                       "versionComment": Report.counts(register, now: now)])
                    } else {
                        link.pendingDoc = send("attach_file", ["project": link.project, "fileName": staged, "displayName": name,
                                                               "docType": "Register",
                                                               "docSummary": "Every AI on " + (link.isTeam ? (link.machine ?? "this Mac") : "this Mac")
                                                                   + ", with the decision on each. \(Product.name) adds a version whenever something changes."])
                        link.registerDocCreated = true
                    }
                    link.registerHash = hash
                    out.registerFiled = true
                }
            }
        }
        return out
    }

    /// WorkFlow lists the commands it takes in state.json; 6.1 adds `ask_decision`.
    static func supportsDecisionCards(_ bridge: URL) -> Bool {
        guard let d = try? Data(contentsOf: bridge.appendingPathComponent("state.json")),
              let state = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let ops = state["ops"] as? [String] else { return false }
        return ops.contains("ask_decision")
    }

    /// "🗳 Decided K7M2: allow", "…: allow until 2027-03-31 — a trial", "…: refuse — not ours".
    static func parseDecided(_ text: String) -> (code: String, reply: Reply)? {
        guard text.hasPrefix(decidedPrefix) else { return nil }
        let body = text.dropFirst(decidedPrefix.count)
        guard let colon = body.range(of: ": ") else { return nil }
        let code = String(body[..<colon.lowerBound])
        var rest = String(body[colon.upperBound...]), reason = ""
        if let dash = rest.range(of: " — ") {
            reason = String(rest[dash.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            rest = String(rest[..<dash.lowerBound])
        }
        rest = rest.trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("allow until ") {
            guard let until = Format.parseDay(String(rest.dropFirst("allow until ".count)), endOfDay: true) else { return nil }
            return (code, Reply(state: .allowed, until: until, reason: reason))
        }
        switch rest {
        case "allow": return (code, Reply(state: .allowed, until: nil, reason: reason))
        case "refuse": return (code, Reply(state: .denied, until: nil, reason: reason))
        default: return nil
        }
    }

    static func snapshotDate(_ value: Any?) -> Date? {
        guard let s = value as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: wording

    static func title(_ item: Item, now: Date, machine: String? = nil) -> String {
        let what: String
        switch item.kind {
        case .app: what = "app"
        case .process: what = "running program"
        case .autostart: what = "start-up job"
        case .mcp: what = "MCP server"
        case .port: what = "model server port"
        case .cli: what = "command-line assistant"
        case .key: what = "AI key name"
        case .extension: what = "browser extension"
        case .plugin: what = "Claude Code plugin"
        case .approval: what = "pre-approved actions"
        case .hook: what = "hooks"
        case .writer: what = "assistant writing into WorkFlow"
        }
        let verb = item.status(now: now) == .unexpected ? "Check" : "Decide"
        return "\(verb): \(item.name) (\(what))" + (machine.map { " · \($0)" } ?? "")
    }

    static func notes(_ item: Item, now: Date, machine: String? = nil) -> String {
        var lines = [item.why(now: now).prefix(1).uppercased() + item.why(now: now).dropFirst() + ".", ""]
        if let machine { lines.insert("Mac: \(machine)", at: 0) }
        if let v = item.verdict, v.state == .allowed, let until = v.until {
            lines.insert("Allowed by \(v.by) on \(Format.day(v.at)) until \(Format.day(until))"
                         + (v.reason.isEmpty ? "." : ": \(v.reason)."), at: 0)
        }
        for k in item.detail.keys.sorted() { lines.append("\(k): \(item.detail[k]!)") }
        lines += ["first seen: \(Format.day(item.firstSeen))", "id: \(item.id)", "",
                  "To decide, use the card below: Allow, Allow until a date, or Refuse.",
                  "Or reply with a reason: \"allow, because ...\", \"allow until 2027-03-31, ...\" or \"deny, because ...\".",
                  "\(Product.name) records it at its next scan."]
        return lines.joined(separator: "\n")
    }

    struct Reply { var state: Verdict.State; var until: Date?; var reason: String }

    /// "allow, used for client work", "Deny: not ours", "allow until 2027-03-31 trial".
    static func parse(_ text: String) -> Reply? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = t.prefix { $0.isLetter }.lowercased()
        let state: Verdict.State
        switch first {
        case "allow", "allowed", "approve", "approved", "yes", "ok", "okay", "keep": state = .allowed
        case "deny", "denied", "refuse", "refused", "no", "block", "remove", "reject": state = .denied
        default: return nil
        }
        var rest = String(t.dropFirst(first.count))
        func trimLead(_ s: String) -> String {
            String(s.drop { $0 == " " || $0 == "," || $0 == ":" || $0 == "." || $0 == "-" || $0 == "—" })
        }
        rest = trimLead(rest)
        var until: Date?
        if state == .allowed, rest.lowercased().hasPrefix("until ") {
            let dateText = String(rest.dropFirst(6).prefix(10))
            if let d = Format.parseDay(dateText, endOfDay: true) {
                until = d
                rest = trimLead(String(rest.dropFirst(6 + 10)))
            }
        }
        for lead in ["because ", "since "] where rest.lowercased().hasPrefix(lead) {
            rest = String(rest.dropFirst(lead.count))
        }
        return Reply(state: state, until: until, reason: rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
