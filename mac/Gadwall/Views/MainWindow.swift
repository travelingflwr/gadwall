import NodKit
import SwiftUI

/// The main window: a sidebar of places to look, the board by default.
struct MainWindow: View {
    @Environment(Agentpad.self) private var agentpad
    @State private var section: Section? = .agents

    enum Section: Hashable { case needsYou, agents }

    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                Label("Needs you", systemImage: AgentLook.needs.symbol)
                    .badge(agentpad.needsYou)
                    .tag(Section.needsYou)
                Label("Agents", systemImage: "rectangle.stack")
                    .tag(Section.agents)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            switch section ?? .agents {
            case .needsYou: NeedsYouList()
            case .agents: AgentsPage()
            }
        }
        .onChange(of: agentpad.needsYou) { old, new in
            // Something new needs you: show it.
            if new > old { section = .needsYou }
        }
    }
}

struct AgentsPage: View {
    @Environment(Agentpad.self) private var agentpad
    @State private var stopError: String?

    var body: some View {
        let snap = agentpad.snapshot
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ConnectionLine()
                if let stopError { Text(stopError).foregroundStyle(Theme.removed).font(.callout) }
                AgentBoard(snapshot: snap) { agent in actions(for: agent) }
                if snap.agents.isEmpty, agentpad.connection == .live {
                    ContentUnavailableView("No agents running", systemImage: "moon.zzz",
                                           description: Text("Start Claude Code in Rex, or start one from your iPhone, and it shows up here."))
                }
            }
            .padding(20)
        }
        .navigationTitle("Agents")
        .toolbar {
            ToolbarItem {
                Button { agentpad.restart() } label: { Label("Reconnect", systemImage: "arrow.clockwise") }
            }
        }
    }

    private func actions(for agent: Agent) -> AgentCardActions {
        AgentCardActions(
            go: agent.state == .working ? { Task { await stop(agent) } } : nil,
            goLabel: "Stop",
            openURL: { NSWorkspace.shared.open($0) },
            openPath: { NSWorkspace.shared.open(URL(fileURLWithPath: $0)) })
    }

    private func stop(_ agent: Agent) async {
        do {
            try await agentpad.interrupt(agent)
            stopError = nil
        } catch {
            stopError = Agentpad.describe(error)
        }
    }
}

struct NeedsYouList: View {
    @Environment(Agentpad.self) private var agentpad

    var body: some View {
        let reqs = agentpad.snapshot.requests
        Group {
            if reqs.isEmpty {
                ContentUnavailableView("Nothing needs you", systemImage: "checkmark.circle",
                                       description: Text("Requests and questions from your agents show up here."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(reqs) { RequestCard(request: $0, compact: false) }
                    }
                    .padding(20)
                }
            }
        }
        .navigationTitle("Needs you")
    }
}
