import NodKit
import SwiftUI

/// Gadwall for Mac: your agents (through agentpad) and, later, your work
/// (through gad), in one native app. A menu bar item says when something
/// needs you; the window has the board and the requests; Settings has
/// agentpad's settings, your paired phones and the bridge.
@main
struct GadwallApp: App {
    @State private var agentpad: Agentpad

    init() {
        let a = Agentpad()
        _agentpad = State(initialValue: a)
        Task { @MainActor in a.start() }
    }

    var body: some Scene {
        Window("Gadwall", id: "main") {
            MainWindow()
                .environment(agentpad)
                .frame(minWidth: 720, minHeight: 480)
        }
        .defaultSize(width: 960, height: 720)

        MenuBarExtra {
            MenuBarView()
                .environment(agentpad)
        } label: {
            MenuBarLabel(needsYou: agentpad.needsYou, live: agentpad.connection == .live)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(agentpad)
        }
    }
}

/// The menu bar item: a bird, filled with the count when something needs you.
struct MenuBarLabel: View {
    var needsYou: Int
    var live: Bool

    var body: some View {
        if needsYou > 0 {
            HStack(spacing: 2) {
                Image(systemName: "bird.fill")
                Text("\(needsYou)")
            }
        } else {
            Image(systemName: live ? "bird" : "bird.circle")
        }
    }
}
