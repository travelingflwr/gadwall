import NodKit
import SwiftUI

/// The menu bar popover: what needs you first, then who's working, then the
/// way into the app.
struct MenuBarView: View {
    @Environment(Agentpad.self) private var agentpad
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let snap = agentpad.snapshot
        VStack(alignment: .leading, spacing: 10) {
            ConnectionLine()

            if !snap.requests.isEmpty {
                Text("Needs you").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(snap.requests.prefix(4)) { req in
                    RequestCard(request: req, compact: true)
                }
                if snap.requests.count > 4 {
                    Button("\(snap.requests.count - 4) more…") { open() }.buttonStyle(.link)
                }
            }

            let working = snap.agents.filter { $0.state == .working }
            if !working.isEmpty {
                Text("Working").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(working) { a in
                    HStack(spacing: 6) {
                        Circle().fill(Theme.working).frame(width: 7, height: 7)
                        Text(a.project).fontWeight(.medium)
                        Text(a.activity ?? "Working").foregroundStyle(.secondary).lineLimit(1)
                    }
                    .font(.callout)
                }
            }

            if snap.requests.isEmpty, working.isEmpty, agentpad.connection == .live {
                Text(snap.agents.isEmpty ? "No agents running." : "Nothing needs you. \(snap.agents.count) idle.")
                    .foregroundStyle(.secondary)
            }

            Divider()
            HStack {
                Button("Open Gadwall") { open() }
                Spacer()
                Button("Settings…") {
                    NSApp.activate()
                    openSettings()
                }
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 380)
    }

    private func open() {
        NSApp.activate()
        openWindow(id: "main")
    }
}

/// Whether the bridge is there, in a line, with a way to try again.
struct ConnectionLine: View {
    @Environment(Agentpad.self) private var agentpad

    var body: some View {
        switch agentpad.connection {
        case .live:
            EmptyView()
        case .connecting:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Connecting to agentpad…").foregroundStyle(.secondary) }
        case .down(let why):
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.needs)
                Text(why).foregroundStyle(.secondary)
                Spacer()
                Button("Retry") { agentpad.restart() }
            }
        }
    }
}
