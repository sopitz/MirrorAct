// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SwiftUI

/// Settings → Remote (experimental): programs and AI agents control the mirrored devices over
/// HTTP, as REST calls or as an MCP server (`RemoteAPIController`). The page turns the API on,
/// says where it listens or why it cannot, and hands out the token and ready-made text for
/// setting up a client. The token is shown only on request and never leaves the page except by
/// the user's copying.
struct RemoteSettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var remote: RemoteAPIController

    /// Fixed content for the README picture (`Showcase`): the page with the API on and a made-up
    /// token, which neither reads nor changes the settings
    struct Preview {
        var port: Int
        var network: Bool
        var state: RemoteServer.State
        var token: String
    }
    private let preview: Preview?

    /// the port as typed; it takes effect with Apply or Return
    @State private var port: String
    @State private var tokenShown = false
    @State private var confirmingNewToken = false
    /// what was copied a moment ago, for the button that says so
    @State private var copied: Copy?

    private enum Copy {
        case token, claudeCode, curl
    }

    /// `remote`: the app's controller unless the caller gives another
    init(remote: RemoteAPIController? = nil, preview: Preview? = nil) {
        _remote = ObservedObject(wrappedValue: remote ?? .shared)
        self.preview = preview
        _port = State(initialValue: String(preview?.port ?? AppSettings.shared.remoteAPIPort))
    }

    private var enabled: Binding<Bool> { preview == nil ? $settings.remoteAPIEnabled : .constant(true) }
    private var network: Binding<Bool> { preview.map { .constant($0.network) } ?? $settings.remoteAPINetwork }
    private var isOn: Bool { preview != nil || settings.remoteAPIEnabled }
    private var appliedPort: Int { preview?.port ?? settings.remoteAPIPort }
    private var state: RemoteServer.State { preview?.state ?? remote.state }
    private var token: String? { preview?.token ?? remote.token }

    /// The ports a user may choose: not the well-known ones below 1024, which belong to system
    /// services
    static let ports = 1024...65535

    private var typedPort: Int? {
        Int(port.trimmingCharacters(in: .whitespaces)).flatMap { Self.ports.contains($0) ? $0 : nil }
    }

    var body: some View {
        Form {
            Section {
                Text("Experimental: the remote API is still being tried out and can go wrong.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("Allow remote control (API and MCP)", isOn: enabled)
                Text("Programs and AI agents that have the token can then see and control the mirrored devices, through REST calls or as an MCP server.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if isOn {
                    status
                }
            }
            Section("Network") {
                Toggle("Reachable from other devices in the network", isOn: network)
                Text("Off, only programs on this Mac can connect. On, so can devices in your network that have the token; the connection is not encrypted. From outside your network, use a tunnel such as Tailscale or Cloudflare Tunnel (see the README), never a plain port forward.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Port") {
                    HStack {
                        TextField("Port", text: $port, prompt: Text(verbatim: "\(AppSettings.defaultRemoteAPIPort)"))
                            .labelsHidden()
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                            .onSubmit(applyPort)
                        Button("Apply", action: applyPort)
                            .disabled(typedPort == nil || typedPort == appliedPort)
                    }
                }
                if typedPort == nil {
                    Text("Choose a port from 1024 to 65535.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if isOn {
                tokenSection
                setupSection
            }
            Section {
                Label {
                    Text("Whoever has the token can control every mirrored device: tap, type, read the screen and record it. Keep it secret, and make a new one if it got out.")
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                }
                .font(.caption)
                Link("Remote control in the README", destination: Self.readme)
                    .font(.caption)
            }
        }
        .formStyle(.grouped)
    }

    private func applyPort() {
        guard preview == nil, let typedPort, typedPort != settings.remoteAPIPort else { return }
        settings.remoteAPIPort = typedPort
    }

    // MARK: Status

    private var status: some View {
        let (symbol, color, text) = statusLine
        return Label {
            Text(text)
                .textSelection(.enabled)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(color)
        }
        .font(.caption)
    }

    /// Where the API listens, or why it does not
    private var statusLine: (symbol: String, color: Color, text: String) {
        if preview == nil, remote.tokenProblem == .unreadable {
            return ("exclamationmark.triangle.fill", .orange,
                    String(localized: "The token could not be read from the keychain – make a new one below."))
        }
        switch state {
        case .stopped, .starting:
            return ("hourglass", .secondary, String(localized: "Starting …"))
        case let .listening(port):
            // as digits only: a number would be written with the locale's grouping ("8.790")
            let port = String(port)
            guard network.wrappedValue else {
                return ("checkmark.circle.fill", .green,
                        String(localized: "Listening on port \(port) – only programs on this Mac can connect."))
            }
            let addresses = preview == nil ? RemoteAPIController.networkAddresses() : []
            if addresses.isEmpty {
                return ("checkmark.circle.fill", .green,
                        String(localized: "Listening on port \(port) – also for other devices in the network."))
            }
            return ("checkmark.circle.fill", .green,
                    String(localized: "Listening on port \(port) – also for other devices in the network, at \(addresses.joined(separator: ", "))."))
        case let .failed(.portInUse(port)):
            return ("exclamationmark.triangle.fill", .orange,
                    String(localized: "Port \(String(port)) is in use by another program – choose another port."))
        case let .failed(.other(message)):
            return ("exclamationmark.triangle.fill", .orange,
                    String(localized: "MirrorAct can’t listen on port \(String(appliedPort)): \(message)"))
        }
    }

    // MARK: Token

    private var tokenSection: some View {
        Section("Token") {
            if let token {
                Text(verbatim: tokenShown ? token : Self.masked(token))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if preview == nil, remote.tokenProblem == .notStored {
                Text("The token could not be stored in the keychain. It works until MirrorAct quits.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if let token {
                    Button(tokenShown ? String(localized: "Hide") : String(localized: "Show")) { tokenShown.toggle() }
                    Button(copied == .token ? String(localized: "Copied") : String(localized: "Copy")) {
                        copy(token, as: .token)
                    }
                }
                Spacer()
                Button("New Token …") { confirmingNewToken = preview == nil }
            }
            .confirmationDialog("Replace the token?", isPresented: $confirmingNewToken) {
                Button("New Token", role: .destructive) {
                    tokenShown = false
                    remote.newToken()
                }
            } message: {
                Text("Every client that uses the current token stops working until you give it the new one.")
            }
        }
    }

    /// The prefix and the last four characters, so that two tokens can be told apart without
    /// showing either
    static func masked(_ token: String) -> String {
        let prefix = token.hasPrefix(RemoteToken.prefix) ? RemoteToken.prefix : ""
        return prefix + String(repeating: "•", count: 20) + token.suffix(4)
    }

    // MARK: Setting up a client

    private var setupSection: some View {
        Section("Set up a client") {
            LabeledContent {
                Button(copied == .claudeCode ? String(localized: "Copied") : String(localized: "Copy Command")) {
                    if let token { copy(Self.claudeCodeCommand(port: appliedPort, token: token), as: .claudeCode) }
                }
                .disabled(token == nil)
            } label: {
                Text(verbatim: "Claude Code")
            }
            LabeledContent {
                Button(copied == .curl ? String(localized: "Copied") : String(localized: "Copy Example")) {
                    if let token { copy(Self.curlExample(port: appliedPort, token: token), as: .curl) }
                }
                .disabled(token == nil)
            } label: {
                Text(verbatim: "curl")
            }
            Text("The copied text contains the token. Other MCP clients connect to \(Self.mcpAddress(port: appliedPort)) with the header “Authorization: Bearer” and the token.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    static func mcpAddress(port: Int) -> String { "http://127.0.0.1:\(port)/mcp" }

    /// What adds MirrorAct to Claude Code as an MCP server
    static func claudeCodeCommand(port: Int, token: String) -> String {
        "claude mcp add --transport http mirroract \(mcpAddress(port: port)) --header \"Authorization: Bearer \(token)\""
    }

    /// A first REST call: the devices MirrorAct mirrors or can mirror
    static func curlExample(port: Int, token: String) -> String {
        "curl -H \"Authorization: Bearer \(token)\" http://127.0.0.1:\(port)/v1/devices"
    }

    private func copy(_ text: String, as kind: Copy) {
        guard preview == nil else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = kind
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if copied == kind { copied = nil }
        }
    }

    /// The README's section on the remote API, in German for the German app
    static var readme: URL {
        Bundle.main.preferredLocalizations.first == "de"
            ? URL(string: "https://github.com/sopitz/MirrorAct/blob/main/README.de.md#fernsteuerung-api-und-mcp")!
            : URL(string: "https://github.com/sopitz/MirrorAct#remote-control-api-and-mcp")!
    }
}
