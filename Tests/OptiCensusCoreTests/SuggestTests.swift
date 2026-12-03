import XCTest
@testable import OptiCensusCore

/// Suggestions: the rules, an assistant behind a command, and the promise
/// that neither ever decides.
final class SuggestTests: XCTestCase {
    var register = Register()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let app = "app:com.ollama.ollama", running = "process:ollama", port = "port:11434:ollama", other = "cli:aider"

    override func setUp() {
        let found = [
            Found(kind: .app, key: app, name: "Ollama", detail: ["path": "/Applications/Ollama.app"], fingerprint: "a1"),
            Found(kind: .process, key: running, name: "ollama", detail: ["program": "ollama"], fingerprint: "r1"),
            Found(kind: .port, key: port, name: "Ollama", detail: ["reach": "the network"], fingerprint: "p1", exposed: true),
            Found(kind: .cli, key: other, name: "aider", detail: ["path": "/usr/local/bin/aider"], fingerprint: "c1"),
        ]
        _ = Engine.reconcile(found: Dictionary(uniqueKeysWithValues: found.map { ($0.key, $0) }), now: now, register: &register)
    }

    func decide(_ state: Verdict.State, _ key: String, until: Date? = nil, at: Date? = nil) {
        _ = Engine.decide(state, keys: [key], until: until, by: "alex", reason: "", now: at ?? now, register: &register)
    }

    func testNothingDecidedNothingSuggested() {
        XCTAssertTrue(Suggest.applyRules(register: &register, now: now).isEmpty)
    }

    func testWhatBelongsWithAnAllowedItemIsSuggestedAllowed() {
        decide(.allowed, app)
        let events = Suggest.applyRules(register: &register, now: now.addingTimeInterval(60))
        XCTAssertEqual(events.map(\.key), [running])
        XCTAssertEqual(events.map(\.type), [.suggested])
        let s = register.items[running]!.suggestion!
        XCTAssertEqual(s.state, .allowed)
        XCTAssertEqual(s.by, "OptiCensus rules")
        XCTAssertTrue(s.reason.hasPrefix("it belongs with Ollama (app), allowed by alex"))
        XCTAssertNil(register.items[running]!.verdict, "a suggestion is not a decision")
        XCTAssertEqual(register.items[running]!.status(now: now), .needsDecision)
        XCTAssertNil(register.items[other]!.suggestion, "nothing is known about aider")
    }

    func testOpenToTheNetworkIsNeverSuggestedAllowed() {
        decide(.allowed, app)
        _ = Suggest.applyRules(register: &register, now: now)
        XCTAssertNil(register.items[port]!.suggestion)
    }

    func testWhatBelongsWithARefusedItemIsSuggestedRefused() {
        decide(.denied, app)
        _ = Suggest.applyRules(register: &register, now: now)
        XCTAssertEqual(register.items[running]!.suggestion?.state, .denied)
        XCTAssertEqual(register.items[port]!.suggestion?.state, .denied, "refusing is suggested even for what is exposed")
    }

    func testAnEndedAllowanceOnAnUnchangedItemIsSuggestedAgainForAsLong() {
        decide(.allowed, other, until: now.addingTimeInterval(90 * 86_400))
        let later = now.addingTimeInterval(91 * 86_400)
        XCTAssertEqual(register.items[other]!.status(now: later), .needsDecision)
        _ = Suggest.applyRules(register: &register, now: later)
        let s = register.items[other]!.suggestion!
        XCTAssertEqual(s.state, .allowed)
        XCTAssertEqual(s.until!.timeIntervalSince(later), 90 * 86_400, accuracy: 1)
    }

    func testAChangedItemGetsNoSuggestionAndDropsItsOldOne() {
        decide(.allowed, app)
        _ = Suggest.applyRules(register: &register, now: now)
        XCTAssertNotNil(register.items[running]!.currentSuggestion(now: now))
        register.items[running]!.fingerprint = "r2"
        XCTAssertNil(register.items[running]!.currentSuggestion(now: now), "it spoke about the item as it was")
        decide(.allowed, other)
        register.items[other]!.fingerprint = "c2"
        _ = Suggest.applyRules(register: &register, now: now)
        XCTAssertNil(register.items[other]!.suggestion, "changed since it was allowed: that wants a look")
    }

    func testADecisionRetiresTheSuggestion() {
        decide(.allowed, app)
        _ = Suggest.applyRules(register: &register, now: now)
        decide(.denied, running, at: now.addingTimeInterval(10))
        XCTAssertNil(register.items[running]!.currentSuggestion(now: now.addingTimeInterval(20)))
    }

    func testTheSameSuggestionIsRecordedOnce() {
        decide(.allowed, app)
        XCTAssertEqual(Suggest.applyRules(register: &register, now: now).count, 1)
        XCTAssertEqual(Suggest.applyRules(register: &register, now: now.addingTimeInterval(3600)).count, 0)
    }

    func testAcceptingASuggestionIsThePersonsDecisionWithTheReasonKept() {
        decide(.allowed, app)
        _ = Suggest.applyRules(register: &register, now: now)
        let later = now.addingTimeInterval(60)
        let events = Suggest.accept(keys: [running, other], by: "alex", register: &register, now: later)
        XCTAssertEqual(events.map(\.type), [.allowed], "aider had no suggestion, so nothing was decided for it")
        let v = register.items[running]!.verdict!
        XCTAssertEqual(v.by, "alex")
        XCTAssertTrue(v.reason.hasPrefix("As suggested by OptiCensus rules: it belongs with Ollama"))
        XCTAssertNil(register.items[other]!.verdict)
        XCTAssertEqual(register.items[running]!.status(now: later), .allowed)
    }

    // MARK: an assistant

    func testAnAssistantsAnswersAreRecordedAsSuggestionsOnly() throws {
        let ids = [running, port, other].map { register.items[$0]!.id }
        var sent = ""
        let events = try Suggest.ask(.init(command: "fake", name: "Claude"), register: &register, now: now) { _, prompt, _ in
            sent = prompt
            return """
            Here you go:
            [{"id": "\(ids[0])", "verdict": "allow", "reason": "It is the Ollama you run."},
             {"id": "\(ids[1])", "verdict": "allow", "reason": "Same."},
             {"id": "\(ids[2])", "verdict": "unsure", "reason": "I do not know it."},
             {"id": "nope00", "verdict": "deny", "reason": "Made up."}]
            """
        }
        XCTAssertTrue(sent.contains("\"name\" : \"aider\""))
        XCTAssertEqual(events.map(\.key), [running], "unsure, an unknown id and allow-on-exposed record nothing")
        XCTAssertEqual(register.items[running]!.suggestion?.by, "Claude")
        XCTAssertTrue(register.items.values.allSatisfy { $0.verdict == nil })
    }

    func testAReplyThatIsNotTheJSONRecordsNothing() {
        XCTAssertThrowsError(try Suggest.ask(.init(command: "fake", name: "Claude"), register: &register, now: now) { _, _, _ in "I would allow them all." })
        XCTAssertTrue(register.items.values.allSatisfy { $0.suggestion == nil })
    }

    func testARealCommandIsRunWithThePromptOnItsInput() throws {
        let out = try Suggest.shell("grep -c ITEMS", "one\nITEMS\ntwo\n", 10)
        XCTAssertEqual(out.trimmingCharacters(in: .whitespacesAndNewlines), "1")
        XCTAssertThrowsError(try Suggest.shell("exit 3", "", 10))
    }

    func testCardLine() {
        let until = Format.parseDay("2027-03-31", endOfDay: true)!
        XCTAssertEqual(Suggest.cardLine(Suggestion(state: .allowed, until: until, by: "Claude", reason: "a trial", at: now, fingerprint: "x")),
                       "Suggested by Claude: allow until 2027-03-31 — a trial")
        XCTAssertEqual(Suggest.cardLine(Suggestion(state: .denied, by: "OptiCensus rules", reason: "", at: now, fingerprint: "x")),
                       "Suggested by OptiCensus rules: refuse")
    }

    func testAnOlderRegisterWithoutSuggestionsStillLoads() throws {
        var data = try Store.encoder.encode(register)
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var items = json["items"] as! [String: [String: Any]]
        for k in items.keys { items[k]!["suggestion"] = nil }
        json["items"] = items
        data = try JSONSerialization.data(withJSONObject: json)
        XCTAssertEqual(try Store.decoder.decode(Register.self, from: data).items.count, 4)
    }
}
