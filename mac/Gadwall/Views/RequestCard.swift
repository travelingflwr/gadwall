import NodKit
import SwiftUI

/// One request an agent is waiting on: what it wants, and the answers. The
/// bridge checks every answer as it does the phone's: Allow arms after a
/// moment, a dangerous one needs confirming, and what can't be shown whole
/// can only be denied.
struct RequestCard: View {
    @Environment(Agentpad.self) private var agentpad
    var request: AgentRequest
    /// The menu bar's short form: no diff, and the first lines only.
    var compact: Bool

    @State private var picks: [String: String] = [:]
    @State private var busy = false
    @State private var error: String?
    @State private var confirming: Answer?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(request.project).font(.headline)
                Text(request.label).foregroundStyle(.secondary)
                Spacer()
                if request.isDangerous {
                    Label("Destroys things", systemImage: "exclamationmark.octagon.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(Theme.removed)
                }
            }
            if request.isQuestion {
                questions
            } else {
                Text(request.title).fontWeight(.medium)
                if let detail = request.detail { Text(detail).font(.callout).foregroundStyle(.secondary) }
                code
                if let warning = request.warning { Text(warning).font(.callout).foregroundStyle(Theme.removed) }
                buttons
            }
            if let error { Text(error).font(.callout).foregroundStyle(Theme.removed) }
        }
        .padding(compact ? 10 : 14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .confirmationDialog(confirmTitle, isPresented: .constant(confirming != nil), presenting: confirming) { a in
            Button(request.act ?? "Allow", role: a.decision == "allow" ? .destructive : nil) {
                Task { await send(Answer(decision: a.decision, confirm: true)) }
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        }
    }

    private var confirmTitle: String {
        confirming?.decision == "always"
            ? "Always allow: \(request.always ?? "")?"
            : (request.confirm ?? "Are you sure?")
    }

    @ViewBuilder private var code: some View {
        if let lines = request.lines, !lines.isEmpty {
            let shown = compact ? Array(lines.prefix(4)) : lines
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, l in
                    Text(l.op == " " ? "  " + l.text : l.op + " " + l.text)
                        .foregroundStyle(l.op == "+" ? Theme.added : l.op == "-" ? Theme.removed : .primary)
                }
                if compact, lines.count > 4 { Text("… \(lines.count - 4) more lines").foregroundStyle(.secondary) }
            }
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.code, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if !request.text.isEmpty {
            Text(request.text)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(compact ? 3 : nil)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.code, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        if !compact, let prose = request.prose { Text(prose).font(.callout) }
    }

    private var buttons: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { ctx in
            let armed = ctx.date >= request.armedAt
            HStack {
                Button("Deny") { Task { await send(Answer(decision: "deny")) } }
                Spacer()
                if request.canAlwaysAllow, !request.tooLongToAllow, !request.isDangerous {
                    Button("Always") { confirming = Answer(decision: "always") }
                        .disabled(!armed || busy)
                        .help("Always allow: \(request.always ?? "")")
                }
                Button(request.act ?? "Allow") {
                    if request.isDangerous {
                        confirming = Answer(decision: "allow")
                    } else {
                        Task { await send(Answer(decision: "allow")) }
                    }
                }
                .keyboardShortcut(compact ? nil : .defaultAction)
                .tint(request.isDangerous ? Theme.removed : nil)
                .disabled(!armed || busy || request.tooLongToAllow)
                .help(request.tooLongToAllow ? "Too long to show here in full: answer it in the terminal, or deny it" : "")
            }
            .disabled(busy)
        }
    }

    @ViewBuilder private var questions: some View {
        let qs = request.questions ?? []
        ForEach(qs, id: \.question) { q in
            VStack(alignment: .leading, spacing: 6) {
                Text(q.question).fontWeight(.medium)
                ForEach(q.options, id: \.label) { o in
                    Button {
                        picks[q.question] = o.label
                    } label: {
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: picks[q.question] == o.label ? "largecircle.fill.circle" : "circle")
                            VStack(alignment: .leading) {
                                Text(o.label)
                                if !compact, let d = o.description, !d.isEmpty {
                                    Text(d).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        HStack {
            Spacer()
            Button("Answer") { Task { await send(Answer(decision: "answer", answers: picks)) } }
                .disabled(busy || qs.contains { picks[$0.question] == nil })
        }
    }

    private func send(_ answer: Answer) async {
        confirming = nil
        busy = true
        defer { busy = false }
        do {
            try await agentpad.answer(request, answer)
            error = nil
        } catch {
            self.error = Agentpad.describe(error)
        }
    }
}
