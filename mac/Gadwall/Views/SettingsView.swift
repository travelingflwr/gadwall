import CoreImage.CIFilterBuiltins
import NodKit
import SwiftUI

/// Settings: agentpad's own settings, the phones paired with it, and the
/// bridge. Everything goes through the bridge's API for apps on this Mac.
struct SettingsView: View {
    var body: some View {
        TabView {
            AgentSettings().tabItem { Label("Agents", systemImage: "rectangle.stack") }
            DevicesSettings().tabItem { Label("Phones", systemImage: "iphone") }
            BridgeSettings().tabItem { Label("Bridge", systemImage: "antenna.radiowaves.left.and.right") }
        }
        .frame(width: 560, height: 460)
    }
}

// MARK: - Agents

struct AgentSettings: View {
    @Environment(Agentpad.self) private var agentpad
    @State private var settings: [Setting] = []
    @State private var error: String?

    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(Theme.removed) }
            ForEach(settings) { s in
                VStack(alignment: .leading, spacing: 4) {
                    Picker(s.label, selection: binding(for: s)) {
                        ForEach(s.values ?? [s.value], id: \.self) { v in
                            Text(v.capitalized).tag(v)
                        }
                    }
                    .disabled(s.fromEnv)
                    Text(s.fromEnv ? "Set by \(s.env) in your environment, which wins over this setting." : s.help)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .task { await load() }
    }

    private func binding(for s: Setting) -> Binding<String> {
        Binding(
            get: { settings.first { $0.key == s.key }?.value ?? s.value },
            set: { v in Task { await save(s.key, v) } })
    }

    private func load() async {
        do {
            settings = try await agentpad.settings()
            error = nil
        } catch {
            self.error = Agentpad.describe(error)
        }
    }

    private func save(_ key: String, _ value: String) async {
        do {
            settings = try await agentpad.save([key: value])
            error = nil
        } catch {
            self.error = Agentpad.describe(error)
        }
    }
}

// MARK: - Phones

struct DevicesSettings: View {
    @Environment(Agentpad.self) private var agentpad
    @State private var devices: [Device] = []
    @State private var error: String?
    @State private var offer: PairingOffer?
    @State private var removing: Device?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error { Text(error).foregroundStyle(Theme.removed) }
            List {
                ForEach(devices) { d in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name).fontWeight(.medium)
                            Text(seen(d)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Can type", isOn: Binding(get: { d.canType }, set: { v in Task { await trust(d, v) } }))
                            .help("Lets this phone send messages of its own and start agents, not only a card's suggestions.")
                        Button(role: .destructive) { removing = d } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Unpair: its token stops working now")
                    }
                }
            }
            .overlay { if devices.isEmpty { Text("No phones paired yet.").foregroundStyle(.secondary) } }
            HStack {
                Text("Pair Gadwall on your iPhone by scanning a code (Gadwall → Settings → Pair with a Mac).")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Pair a Phone…") { Task { await pair() } }
            }
        }
        .padding(20)
        .task { await load() }
        .sheet(item: Binding(get: { offer.map(Offer.init) }, set: { if $0 == nil { offer = nil } })) { o in
            PairingSheet(offer: o.offer) {
                offer = nil
                Task { await load() }
            }
        }
        .confirmationDialog("Unpair \(removing?.name ?? "")?", isPresented: .constant(removing != nil), presenting: removing) { d in
            Button("Unpair", role: .destructive) { Task { await remove(d) } }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { _ in
            Text("Its token stops working at once. Pair it again to bring it back.")
        }
    }

    private struct Offer: Identifiable { var offer: PairingOffer; var id: String { offer.link } }

    private func seen(_ d: Device) -> String {
        var parts: [String] = []
        if let s = d.lastSeen, s > .distantPast { parts.append("seen \(s.formatted(.relative(presentation: .named)))") }
        parts.append(d.push ? "notifications on" : "no notifications")
        return parts.joined(separator: " · ")
    }

    private func run(_ f: () async throws -> [Device]) async {
        do {
            devices = try await f()
            error = nil
        } catch {
            self.error = Agentpad.describe(error)
        }
    }

    private func load() async { await run { try await agentpad.devices() } }
    private func trust(_ d: Device, _ v: Bool) async { await run { try await agentpad.trust(d, v) } }
    private func remove(_ d: Device) async {
        removing = nil
        await run { try await agentpad.remove(d) }
    }

    private func pair() async {
        do {
            offer = try await agentpad.pairingLink()
            error = nil
        } catch {
            self.error = Agentpad.describe(error)
        }
    }
}

/// The pairing code as a QR code, until it's used or runs out.
struct PairingSheet: View {
    var offer: PairingOffer
    var done: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Text("Scan with your iPhone").font(.title2.weight(.semibold))
            if let image = qr(offer.link) {
                Image(nsImage: image).interpolation(.none).resizable().frame(width: 240, height: 240)
            }
            Text("In Gadwall on your iPhone: Settings → Pair with a Mac. The code works once, until \(offer.expires.formatted(date: .omitted, time: .shortened)).")
                .multilineTextAlignment(.center).font(.callout).foregroundStyle(.secondary)
            Button("Done") { done() }.keyboardShortcut(.defaultAction)
        }
        .padding(24)
        .frame(width: 340)
    }

    private func qr(_ text: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: out.transformed(by: CGAffineTransform(scaleX: 8, y: 8)))
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

// MARK: - Bridge

struct BridgeSettings: View {
    @Environment(Agentpad.self) private var agentpad
    @State private var status: BridgeStatus?
    @State private var error: String?

    var body: some View {
        Form {
            if let error {
                Section {
                    Text(error).foregroundStyle(Theme.removed)
                    Text("Start it with: agentpad serve, or its launchd job.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let s = status {
                Section("agentpad serve") {
                    LabeledContent("Version", value: s.version)
                    LabeledContent("Port", value: "\(s.port)")
                    LabeledContent("HTTPS", value: s.https ?? "off")
                    LabeledContent("Notifications", value: s.push ? "on" : "off")
                    LabeledContent("Phones paired", value: "\(s.devices)")
                }
                Section("Agents started from your iPhone") {
                    LabeledContent("Engine", value: s.engine ?? (s.engineError ?? "not found"))
                    LabeledContent("Claude Code", value: s.claude ?? "not found")
                    LabeledContent("Running now", value: "\(s.ownedRunning)")
                }
            }
        }
        .formStyle(.grouped)
        .task { await load() }
        .toolbar { Button("Refresh") { Task { await load() } } }
    }

    private func load() async {
        do {
            status = try await agentpad.status()
            error = nil
        } catch {
            status = nil
            self.error = Agentpad.describe(error)
        }
    }
}
