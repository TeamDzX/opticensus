import SwiftUI
import AppKit
import UserNotifications
import ServiceManagement
@preconcurrency import OptiCensusCore

/// OptiCensus in the menu bar: the register, a decision on each item, a
/// notification when something appears or changes, and a scan every hour.
/// Everything it does goes through OptiCensusCore, so it and the
/// command-line tool keep one register and say the same things.
///
///   OptiCensusBar                     the menu-bar app
///   OptiCensusBar --window            the same panel in an ordinary window
///   OptiCensusBar --store DIR --fixture DIR
///                                     a scratch register and a fake Mac (tests, screenshots)
@main
struct BarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = RegisterModel.shared

    var body: some Scene {
        MenuBarExtra {
            RegisterPanel(model: model)
                .frame(width: 400, height: 560)
        } label: {
            // A shield with a mark while something is unexpected; a count while something waits.
            Image(systemName: model.unexpected > 0 ? "exclamationmark.shield.fill" : "checkmark.shield")
            if model.waiting > 0 { Text("\(model.waiting)") }
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var window: NSWindow?
    var readsWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let model = RegisterModel.shared
        if Notifier.available {
            UNUserNotificationCenter.current().delegate = self
        }
        if CommandLine.arguments.contains("--window") {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 560),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = Product.name
            w.contentView = NSHostingView(rootView: RegisterPanel(model: model).frame(width: 400, height: 560))
            w.center()
            w.makeKeyAndOrderFront(nil)
            window = w
        }
        model.start()
    }

    func showReads() {
        if readsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 460),
                             styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "What \(Product.name) reads"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ScrollView {
                Text(Report.reads()).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding()
            })
            w.center()
            readsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        readsWindow?.makeKeyAndOrderFront(nil)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner])
    }
}

// MARK: - Notifications

enum Notifier {
    /// Only a real app bundle may post; run from a build folder it stays quiet.
    /// And never from a run against a scratch register or a fake Mac.
    static var available: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
            && !CommandLine.arguments.contains("--store") && !CommandLine.arguments.contains("--fixture")
    }

    static func ask() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// One notification for a scan's worth of news, not one per item.
    static func post(_ events: [Event]) {
        let news = events.filter { [.new, .changed, .exposed, .back].contains($0.type) }
        guard available, let text = summary(news) else { return }
        let content = UNMutableNotificationContent()
        content.title = text.title
        content.body = text.body
        if news.contains(where: { $0.type == .exposed || $0.type == .back }) { content.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    static func summary(_ news: [Event]) -> (title: String, body: String)? {
        guard !news.isEmpty else { return nil }
        func names(_ type: Event.EventType) -> [String] { Array(Set(news.filter { $0.type == type }.map(\.name))).sorted() }
        var lines: [String] = []
        for (type, word) in [(Event.EventType.exposed, "Open to the network"), (.back, "Refused, but back"),
                             (.new, "New"), (.changed, "Changed")] {
            let n = names(type)
            guard !n.isEmpty else { continue }
            lines.append("\(word): " + n.prefix(4).joined(separator: ", ") + (n.count > 4 ? " and \(n.count - 4) more" : ""))
        }
        let urgent = news.contains { $0.type == .exposed || $0.type == .back }
        return (urgent ? "\(Product.name): something needs a look" : "\(Product.name): \(news.count) change\(news.count == 1 ? "" : "s")",
                lines.joined(separator: "\n"))
    }
}

// MARK: - The model

@MainActor
final class RegisterModel: ObservableObject {
    static let shared = RegisterModel()

    @Published var register = Register()
    @Published var scanning = false
    @Published var problem: String?
    @Published var linked = false
    @Published var openAtLogin = false

    let store: Store
    let fixture: URL?
    private var timer: Timer?
    private let work = DispatchQueue(label: "opticensus.bar", qos: .utility)

    var now: Date { Date() }
    var unexpected: Int { register.items.values.filter { $0.status(now: now) == .unexpected }.count }
    var waiting: Int { register.items.values.filter { [.unexpected, .needsDecision].contains($0.status(now: now)) }.count }

    init() {
        func value(_ name: String) -> String? {
            let a = CommandLine.arguments
            guard let i = a.firstIndex(of: name), i + 1 < a.count else { return nil }
            return (a[i + 1] as NSString).expandingTildeInPath
        }
        fixture = value("--fixture").map { URL(fileURLWithPath: $0) }
        // As with the command-line tool, a fixture never writes into the real register.
        store = Store(dir: value("--store").map { URL(fileURLWithPath: $0) }
                      ?? fixture?.appendingPathComponent("store") ?? Store.defaultDir())
    }

    func start() {
        reload()
        if #available(macOS 13.0, *), Notifier.available { openAtLogin = SMAppService.mainApp.status == .enabled }
        Notifier.ask()
        // Look now if nobody has within the hour; then every hour, unless the
        // command-line tool's own background scan is installed and does it.
        if register.lastScan.map({ now.timeIntervalSince($0) > 3600 }) ?? true { scan(notify: register.scans > 0) }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.fixture == nil && Schedule.isLoaded { self.reload() } else { self.scan(notify: true) }
            }
        }
    }

    /// The command-line tool or its hourly job may have written since.
    func reload() {
        if let r = try? store.load() { register = r }
        linked = fixture == nil && WorkFlow.Link.load(store) != nil
    }

    func scan(notify: Bool) {
        guard !scanning else { return }
        scanning = true; problem = nil
        let store = store, fixture = fixture
        work.async {
            var failure: String?
            var events: [Event] = []
            do {
                var env = fixture.map { Env.fixture(root: $0) } ?? Env.live()
                env.includeProtected = false           // never raise a macOS permission prompt from the menu bar
                var register = try store.load()
                events = Engine.scan(env: env, signatures: Signatures.load(storeDir: store.dir), register: &register)
                events += Suggest.applyRules(register: &register, now: env.now)
                if let asker = Suggest.Asker.load(store) {
                    do { events += try Suggest.ask(asker, register: &register, now: env.now) } catch { failure = "Suggestions: \(error)" }
                }
                try store.save(register, appending: events)
                if fixture == nil { _ = try WorkFlow.syncIfLinked(store: store, register: &register, events: events, now: env.now) }
            } catch {
                failure = "The scan could not finish: \(error.localizedDescription)"
            }
            let found = events
            DispatchQueue.main.async {
                self.scanning = false
                self.problem = failure
                self.reload()
                if notify { Notifier.post(found) }
            }
        }
    }

    /// A decision, or nil to ask again. Read, change and write in one go, so
    /// a scan that ran meanwhile is not undone.
    func decide(_ state: Verdict.State?, _ keys: [String], until: Date? = nil, reason: String = "") {
        do {
            var register = try store.load()
            let events = Engine.decide(state, keys: keys, until: until, by: NSUserName(), reason: reason,
                                       now: now, register: &register)
            try store.save(register, appending: events)
            if fixture == nil { _ = try WorkFlow.syncIfLinked(store: store, register: &register, events: [], now: now) }
            problem = nil
        } catch {
            problem = "That was not saved: \(error.localizedDescription)"
        }
        reload()
    }

    /// Each suggestion as it was made, with its reason on the record.
    func accept(_ items: [Item]) {
        do {
            var register = try store.load()
            let events = Suggest.accept(keys: items.map(\.key), by: NSUserName(), register: &register, now: now)
            try store.save(register, appending: events)
            if fixture == nil { _ = try WorkFlow.syncIfLinked(store: store, register: &register, events: [], now: now) }
            problem = nil
        } catch {
            problem = "That was not saved: \(error.localizedDescription)"
        }
        reload()
    }

    func setOpenAtLogin(_ on: Bool) {
        guard #available(macOS 13.0, *), Notifier.available else { return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            problem = "Open at login could not be changed: \(error.localizedDescription)"
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - The panel

struct RegisterPanel: View {
    @ObservedObject var model: RegisterModel
    /// The row being answered with a date or a reason: its key, and which.
    @State private var editing: (key: String, refusing: Bool)?
    @State private var until = Calendar.current.date(byAdding: .day, value: 90, to: Date()) ?? Date()
    @State private var reason = ""
    @State private var showAllowed = false
    @State private var showRefused = false

    private var now: Date { Date() }

    private func items(_ status: Status) -> [Item] {
        model.register.sorted().filter { $0.status(now: now) == status }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.register.items.isEmpty {
                Spacer()
                Text(model.scanning ? "Looking at this Mac…" : "Nothing found yet.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        let suggested = (items(.unexpected) + items(.needsDecision)).filter { $0.currentSuggestion(now: now) != nil }
                        if suggested.count > 1 {
                            Button {
                                model.accept(suggested)
                            } label: {
                                Label("Accept \(suggested.count) suggestions", systemImage: "sparkles")
                                    .frame(maxWidth: .infinity)
                            }
                            .controlSize(.large)
                            .help("Allows or refuses each one as suggested, and records the reason")
                        }
                        section(.unexpected, open: .constant(true), collapsible: false)
                        section(.needsDecision, open: .constant(true), collapsible: false)
                        section(.allowed, open: $showAllowed, collapsible: true)
                        section(.notAllowed, open: $showRefused, collapsible: true)
                    }
                    .padding(12)
                }
            }
            Divider()
            footer
        }
        .onAppear { model.reload() }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Product.name).font(.headline)
                Text(Report.counts(model.register, now: now))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer()
            if model.scanning {
                ProgressView().controlSize(.small)
            } else {
                Button { model.scan(notify: false) } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help("Scan now")
            }
        }
        .padding(12)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                if let problem = model.problem {
                    Text(problem).font(.caption).foregroundStyle(.red).lineLimit(2)
                } else {
                    Text(model.register.lastScan.map { "Last scan \(Format.stamp($0))" } ?? "Not scanned yet")
                        .font(.caption).foregroundStyle(.secondary)
                    if model.linked {
                        Text("Linked to WorkFlow").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Menu {
                Button("What \(Product.name) Reads…") { (NSApp.delegate as? AppDelegate)?.showReads() }
                if Notifier.available {
                    Toggle("Open at Login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                }
                Divider()
                Button("Quit \(Product.name)") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder
    private func section(_ status: Status, open: Binding<Bool>, collapsible: Bool) -> some View {
        let group = items(status)
        if !group.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if collapsible {
                    Button { open.wrappedValue.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.caption2)
                            Text("\(status.title) · \(group.count)").font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                } else {
                    Text("\(status.title) · \(group.count)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(status == .unexpected ? Color.red : Color.primary)
                }
                if !collapsible || open.wrappedValue {
                    ForEach(group, id: \.key) { row($0, status) }
                }
            }
        }
    }

    private func row(_ item: Item, _ status: Status) -> some View {
        let suggestion = item.currentSuggestion(now: now)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.body.weight(.medium)).lineLimit(1)
                    Text(detail(item, status)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 6)
                if item.exposed && item.present {
                    Image(systemName: "network").foregroundStyle(.red).help("Open to the network")
                }
                if status == .allowed || status == .notAllowed {
                    Menu {
                        if status == .allowed { Button("Refuse…") { begin(item, refusing: true) } }
                        if status == .notAllowed { Button("Allow") { model.decide(.allowed, [item.key]) } }
                        Button("Decide Again") { model.decide(nil, [item.key]) }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
            if let suggestion {
                Label("Suggested: \(Suggest.line(suggestion))", systemImage: "sparkles")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            if status == .unexpected || status == .needsDecision {
                HStack(spacing: 6) {
                    choice("Allow", "checkmark.circle", .green, filled: suggestion?.state == .allowed && suggestion?.until == nil) {
                        model.decide(.allowed, [item.key])
                    }
                    choice("Allow Until…", "calendar.badge.clock", .accentColor,
                           filled: suggestion?.state == .allowed && suggestion?.until != nil) {
                        if let d = suggestion?.until { until = d }
                        begin(item, refusing: false)
                    }
                    choice("Refuse…", "xmark.circle", .red, filled: suggestion?.state == .denied) {
                        begin(item, refusing: true)
                    }
                }
            }
            if editing?.key == item.key { editor(item) }
        }
        .padding(10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    /// The date or the reason, opened in the row: a popover on a menu-bar
    /// panel closes the panel under it.
    @ViewBuilder
    private func editor(_ item: Item) -> some View {
        let refusing = editing?.refusing == true
        VStack(alignment: .leading, spacing: 6) {
            if !refusing {
                DatePicker("Allowed until", selection: $until, in: Date()..., displayedComponents: .date)
                    .datePickerStyle(.field)
            }
            TextField("Why (optional)", text: $reason)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") { editing = nil }
                Button(refusing ? "Refuse" : "Allow") {
                    if refusing {
                        model.decide(.denied, [item.key], reason: reason)
                    } else {
                        // To the end of the chosen day, as the command line reads a date.
                        let end = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: until) ?? until
                        model.decide(.allowed, [item.key], until: end, reason: reason)
                    }
                    editing = nil
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.top, 2)
    }

    private func begin(_ item: Item, refusing: Bool) {
        reason = ""
        editing = (item.key, refusing)
    }

    private func choice(_ title: String, _ icon: String, _ tint: Color, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                Text(title).lineLimit(1).minimumScaleFactor(0.8)
            }
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .foregroundStyle(filled ? Color.white : tint)
            .background(tint.opacity(filled ? 1 : 0.15), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }

    private func detail(_ item: Item, _ status: Status) -> String {
        var parts = [item.kind.label]
        if let v = item.verdict, status == .allowed || status == .notAllowed {
            parts.append("by \(v.by) on \(Format.day(v.at))")
            if let until = v.until { parts.append("until \(Format.day(until))") }
            if !v.reason.isEmpty { parts.append(v.reason) }
        } else {
            let why = item.why(now: now)
            if !why.isEmpty { parts.append(why) }
        }
        return parts.joined(separator: " · ")
    }
}
