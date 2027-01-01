import SafariServices
import ServiceManagement
import SwiftUI

// PlusOne for Mac: a menu-bar app that owns the site rules and pacing state
// and serves them to the browser extensions on 127.0.0.1.
@main
struct PlusOneMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = SiteStore.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(store)
        } label: {
            Image(systemName: FilterController.shared.status == .on ? "person.2.fill" : "exclamationmark.triangle.fill")
        }
        .menuBarExtraStyle(.window)

        Window("PlusOne Settings", id: "settings") {
            RulesView()
                .environmentObject(store)
                .frame(minWidth: 560, minHeight: 420)
        }
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let server = LocalServer()
    private var coordinator: Coordinator?
    // Keeps App Nap from slowing the app's timers: the filter closes every
    // site when policy pushes stop, and use is counted from twice-a-second
    // polls. Idle sleep is still allowed.
    private let activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "Enforcing site rules")

    // Opens at login. Quitting does not lift any rule: the extension keeps
    // gated sites closed while the app is unreachable, and its gate page
    // reopens the app.
    func applicationDidFinishLaunching(_ notification: Notification) {
        // No launchd agent ships with the app; clear any registration of one
        // so launchd stops trying to start it.
        try? SMAppService.agent(plistName: "com.riverray.PlusOneMac.agent.plist").unregister()
        if SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
        server.start()
        Task { @MainActor in
            let coordinator = Coordinator()
            coordinator.start()
            self.coordinator = coordinator
        }
    }
}

// The menu-bar panel: each site's state, and the way into settings.
struct MenuContent: View {
    @EnvironmentObject private var store: SiteStore
    @ObservedObject private var filter = FilterController.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PlusOne")
                .font(.headline)
            filterStatus
            if store.safariExtensionEnabled == false, filter.status != .on {
                VStack(alignment: .leading, spacing: 6) {
                    Label("The Safari extension is off, so Safari isn't blocked.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Turn It On in Safari") {
                        SFSafariApplication.showPreferencesForExtension(withIdentifier: SiteStore.safariExtensionId)
                    }
                }
            }
            ForEach(store.rules) { rule in
                VStack(alignment: .leading, spacing: 2) {
                    Text(rule.name)
                        .font(.body.weight(.medium))
                    Text(statusText(rule))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            Button("Settings…") {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }
            Button("Quit PlusOne") { NSApp.terminate(nil) }
            Text("Quitting keeps gated sites closed until PlusOne is open again.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 260)
    }

    @ViewBuilder private var filterStatus: some View {
        switch filter.status {
        case .on, .unknown:
            EmptyView()
        case .needsApproval:
            VStack(alignment: .leading, spacing: 6) {
                Label("Allow the PlusOne filter in System Settings to block sites in every browser.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                }
            }
        case .off:
            VStack(alignment: .leading, spacing: 6) {
                Label("The PlusOne filter is off, so sites aren't blocked.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Turn It On") { filter.activate() }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("The PlusOne filter couldn't start: \(message)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { filter.activate() }
            }
        }
    }

    private func statusText(_ rule: SiteRule) -> String {
        guard rule.enabled else { return "Off. Not blocked." }
        let now = store.now
        var text: String
        switch store.status(of: rule, at: now) {
        case .closed:
            text = rule.countdownSeconds == 0
                ? "Closed. Opens when you visit it."
                : "Closed. Opens after a \(clock(TimeInterval(rule.countdownSeconds))) countdown."
        case .countingDown(let remaining): text = "Opening in \(clock(remaining))."
        case .open: text = "Open."
        case .onBreak(let remaining): text = "On a break for \(clock(remaining))."
        case .allowanceSpent(let until): text = "Done for this hour. Back in \(clock(until.timeIntervalSince(now)))."
        }
        if rule.hourlyAllowanceSeconds > 0 {
            let left = max(0, TimeInterval(rule.hourlyAllowanceSeconds) - store.usedThisHour(rule, at: now))
            text += " \(clock(left)) left this hour."
        }
        return text
    }
}

// "m:ss", or "h:mm:ss" past an hour.
func clock(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds.rounded(.up)))
    return s >= 3600
        ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
        : String(format: "%d:%02d", s / 60, s % 60)
}

// The settings window: site rules.
struct RulesView: View {
    @EnvironmentObject private var store: SiteStore
    @State private var selection: UUID?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(store.rules) { rule in
                    Text(rule.name.isEmpty ? "Untitled" : rule.name).tag(rule.id)
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Button {
                        var rule = SiteRule(name: "New site", domains: [], countdownSeconds: 30,
                                            useBeforeBreakSeconds: 0, breakSeconds: 60, hourlyAllowanceSeconds: 0)
                        rule.id = UUID()
                        store.rules.append(rule)
                        selection = rule.id
                    } label: { Image(systemName: "plus") }
                    Button {
                        store.rules.removeAll { $0.id == selection }
                        store.pruneStates()
                        selection = store.rules.first?.id
                    } label: { Image(systemName: "minus") }
                    .disabled(selection == nil)
                    Spacer()
                }
                .buttonStyle(.borderless)
                .padding(8)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            if let rule = store.rules.first(where: { $0.id == selection }) {
                RuleEditor(rule: binding(to: rule))
                    .id(rule.id)
            } else {
                Text("Select a site.")
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { selection = selection ?? store.rules.first?.id }
    }

    // Finds the rule by id on every read and write, so an editor still on
    // screen while its rule is deleted never indexes past the end.
    private func binding(to rule: SiteRule) -> Binding<SiteRule> {
        Binding(
            get: { store.rules.first { $0.id == rule.id } ?? rule },
            set: { edited in
                if let index = store.rules.firstIndex(where: { $0.id == rule.id }) { store.rules[index] = edited }
            }
        )
    }
}

struct RuleEditor: View {
    @Binding var rule: SiteRule
    // The domains as typed. Kept apart from the rule so the field never
    // rewrites text mid-word; the rule takes the parsed domains on each edit.
    @State private var domainsText: String

    init(rule: Binding<SiteRule>) {
        _rule = rule
        _domainsText = State(initialValue: rule.wrappedValue.domains.joined(separator: ", "))
    }

    var body: some View {
        Form {
            Section {
                Toggle("Block this site", isOn: $rule.enabled)
                TextField("Name", text: $rule.name)
                TextField("Domains", text: $domainsText, prompt: Text("x.com, twitter.com"))
                    .onChange(of: domainsText) { _, text in rule.domains = SiteRule.domains(from: text) }
                    .onSubmit { domainsText = rule.domains.joined(separator: ", ") }
            } footer: {
                Text(rule.domains.isEmpty
                     ? "Enter a domain, such as reddit.com. Until then this rule blocks nothing."
                     : rule.domains.count == 1
                         ? "Blocks \(rule.domains[0]) and its subdomains."
                         : "Blocks \(rule.domains.joined(separator: ", ")) and their subdomains.")
            }
            Section {
                Stepper(value: $rule.countdownSeconds, in: 0...600, step: 5) {
                    LabeledContent("Countdown before opening", value: "\(rule.countdownSeconds) s")
                }
                minutesStepper("Use before a break", value: $rule.useBeforeBreakSeconds, off: "No breaks")
                minutesStepper("Break length", value: $rule.breakSeconds, off: "None", from: 1)
                    .disabled(rule.useBeforeBreakSeconds == 0)
                // 60 minutes an hour would be no limit, which 0 already means.
                minutesStepper("Allowed per hour", value: $rule.hourlyAllowanceSeconds, off: "Unlimited", upTo: 59)
            } footer: {
                Text("A break starts after that much continuous use. Stepping away for at least the break length counts as the break. The hourly allowance resets at the top of each hour.")
            }
            Section {
                minutesStepper("Use before a short break", value: $rule.shortUseBeforeBreakSeconds, off: "No short breaks")
                Stepper(value: $rule.shortBreakSeconds, in: 0...600, step: 15) {
                    LabeledContent("Short break length", value: "\(rule.shortBreakSeconds) s")
                }
                .disabled(rule.shortUseBeforeBreakSeconds == 0)
            } footer: {
                Text("A short break comes after that much use since the last break of either kind.")
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private func minutesStepper(_ title: String, value: Binding<Int>, off: String, from minimum: Int = 0,
                                upTo maximum: Int = 240) -> some View {
        Stepper(value: Binding(get: { value.wrappedValue / 60 }, set: { value.wrappedValue = $0 * 60 }), in: minimum...maximum) {
            LabeledContent(title, value: value.wrappedValue == 0 ? off : "\(value.wrappedValue / 60) min")
        }
    }
}
