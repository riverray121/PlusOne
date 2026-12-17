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
                Button("Open System Settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                }
            }
        case .off:
            VStack(alignment: .leading, spacing: 6) {
                Label("The PlusOne filter is off, so sites aren't blocked.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                Button("Turn It On") { filter.activate() }
            }
        case .failed(let message):
            Label("The PlusOne filter couldn't start: \(message)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.callout)
        }
    }

    private func statusText(_ rule: SiteRule) -> String {
        let now = store.now
        var text: String
        switch store.status(of: rule, at: now) {
        case .closed: text = "Closed. Opens after a \(clock(TimeInterval(rule.countdownSeconds))) countdown."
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
                    Text(rule.name).tag(rule.id)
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
            if let index = store.rules.firstIndex(where: { $0.id == selection }) {
                RuleEditor(rule: $store.rules[index])
            } else {
                Text("Select a site.")
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { selection = selection ?? store.rules.first?.id }
    }
}

struct RuleEditor: View {
    @Binding var rule: SiteRule

    private var domains: Binding<String> {
        Binding(
            get: { rule.domains.joined(separator: ", ") },
            set: { text in
                rule.domains = text
                    .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" })
                    .map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "./")) }
                    .filter { !$0.isEmpty }
            }
        )
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $rule.name)
                TextField("Domains", text: domains, prompt: Text("x.com, twitter.com"))
            } footer: {
                Text("Subdomains are included, so youtube.com also covers m.youtube.com.")
            }
            Section {
                Stepper(value: $rule.countdownSeconds, in: 0...600, step: 5) {
                    LabeledContent("Countdown before opening", value: "\(rule.countdownSeconds) s")
                }
                minutesStepper("Use before a break", value: $rule.useBeforeBreakSeconds, off: "No breaks")
                minutesStepper("Break length", value: $rule.breakSeconds, off: "None")
                    .disabled(rule.useBeforeBreakSeconds == 0)
                minutesStepper("Allowed per hour", value: $rule.hourlyAllowanceSeconds, off: "Unlimited")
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

    private func minutesStepper(_ title: String, value: Binding<Int>, off: String) -> some View {
        Stepper(value: Binding(get: { value.wrappedValue / 60 }, set: { value.wrappedValue = $0 * 60 }), in: 0...240) {
            LabeledContent(title, value: value.wrappedValue == 0 ? off : "\(value.wrappedValue / 60) min")
        }
    }
}
