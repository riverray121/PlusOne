import SwiftUI
import FamilyControls

struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @State private var queued: QueuedNotice?

    var body: some View {
        NavigationStack {
            List {
                statusSection
                if appState.pendingUnlock != nil {
                    pendingSection
                }
                if pendingChangeCount > 0 {
                    pendingChangesSection
                }
                blockedListSection
                antiTamperSection
                diagnosticsSection
            }
            .navigationTitle("PlusOne")
            // Summary counts read SharedStore directly; re-render on return
            // from child screens so they never show stale values.
            .onAppear { appState.refresh() }
            // A friend's verdict can land while Home is open; refresh so the
            // pending section and counts follow.
            .onReceive(
                NotificationCenter.default.publisher(for: .plusOnePendingChangesChanged)
                    .receive(on: RunLoop.main)
            ) { _ in
                appState.refresh()
            }
            .queuedChangeAlert($queued)
        }
    }

    private var statusSection: some View {
        Section {
            // Off is a weakening: route through the gate, which may queue it
            // and leave the toggle on.
            Toggle(isOn: Binding(
                get: { appState.protectionEnabled },
                set: { on in
                    if let change = appState.setProtection(on) {
                        queued = QueuedNotice(change)
                    }
                }
            )) {
                Label(
                    appState.protectionEnabled ? "Protection on" : "Protection off",
                    systemImage: appState.protectionEnabled ? "shield.fill" : "shield.slash"
                )
                .foregroundStyle(appState.protectionEnabled ? .green : .secondary)
            }
            .disabled(!hasAnyBlocking)

            ForEach(appState.activeSessions, id: \.id) { session in
                Label(
                    "Unlocked \(session.target.displayNoun): \(durationLabel(session.usageMinutes)) of usage",
                    systemImage: "lock.open.fill"
                )
                .foregroundStyle(.orange)
            }

            ForEach(BreakManager.shared.activeRules) { rule in
                Label(
                    "Break open: \(durationLabel(rule.minutes)) of usage",
                    systemImage: "cup.and.saucer.fill"
                )
                .foregroundStyle(.orange)
            }

            if !hasAnyBlocking {
                Text("Pick at least one app or website to protect.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // Protection is meaningful with any kind of blocking configured, not just
    // selfie-unlock items.
    private var hasAnyBlocking: Bool {
        appState.selfieBlockItemCount > 0
            || SharedStore.shared.hardSelection.itemCount > 0
            || SharedStore.shared.adultFilterEnabled
            || !SharedStore.shared.timeLimitRules.isEmpty
    }

    private var pendingSection: some View {
        Section {
            Button {
                // refresh() opens the capture flow for the stored request.
                appState.refresh()
            } label: {
                Label("Take your unlock selfie", systemImage: "camera.fill")
                    .font(.headline)
            }
        } footer: {
            Text("You tapped unlock on a blocked item. Pass the selfie check to open it.")
        }
    }

    private var blockedListSection: some View {
        Section {
            NavigationLink {
                SelfieBlockView()
            } label: {
                HStack {
                    Label("Selfie-unlock blocks", systemImage: "person.2.fill")
                    Spacer()
                    Text("\(appState.selfieBlockItemCount)")
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                HardBlockView()
            } label: {
                HStack {
                    Label("Hard blocks", systemImage: "nosign")
                    Spacer()
                    Text(hardBlockSummary)
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                TimeLimitsView()
            } label: {
                HStack {
                    Label("Time limits", systemImage: "hourglass")
                    Spacer()
                    Text(timeLimitSummary)
                        .foregroundStyle(.secondary)
                }
            }

            NavigationLink {
                ScheduledBreaksView()
            } label: {
                HStack {
                    Label("Scheduled breaks", systemImage: "cup.and.saucer.fill")
                    Spacer()
                    Text(breakSummary)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Blocking")
        } footer: {
            Text("Four ways to block apps and websites. Each screen explains how it works.")
        }
    }

    private var pendingChangesSection: some View {
        Section {
            NavigationLink {
                PendingChangesView()
            } label: {
                HStack {
                    Label("Pending changes", systemImage: "clock")
                    Spacer()
                    Text("\(pendingChangeCount)")
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Each change takes effect when its countdown ends.")
        }
    }

    private var antiTamperSection: some View {
        Section {
            NavigationLink {
                AntiTamperView()
            } label: {
                HStack {
                    Label("Anti-tamper", systemImage: "lock.shield")
                    Spacer()
                    Text(durationOrOffLabel(SharedStore.shared.delayMinutes))
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Makes loosening your protection slow and deliberate.")
        }
    }

    private var diagnosticsSection: some View {
        Section {
            NavigationLink {
                MonitorLogView()
            } label: {
                Label("Monitor journal", systemImage: "list.bullet.rectangle")
            }
        } footer: {
            Text("Every Screen Time callback PlusOne received, for checking why a limit or session ended.")
        }
    }

    private var pendingChangeCount: Int {
        SharedStore.shared.pendingChanges.count
    }

    private var timeLimitSummary: String {
        let count = SharedStore.shared.timeLimitRules.count
        switch count {
        case 0: return "Off"
        case 1: return "1 limit"
        default: return "\(count) limits"
        }
    }

    private var breakSummary: String {
        let count = SharedStore.shared.breakRules.count
        switch count {
        case 0: return "Off"
        case 1: return "1 break"
        default: return "\(count) breaks"
        }
    }

    private var hardBlockSummary: String {
        let count = SharedStore.shared.hardSelection.itemCount
        let adult = SharedStore.shared.adultFilterEnabled
        switch (count, adult) {
        case (0, false): return "Off"
        case (0, true): return "Adult"
        case (_, false): return "\(count) items"
        case (_, true): return "\(count) items + adult"
        }
    }
}
