import SwiftUI

/// Pairing screen: Mac's Tailscale address, port, and pairing token.
/// Auto-connects on appear when a token is already stored.
struct ConnectView: View {
    @EnvironmentObject private var client: NexusClient

    @AppStorage("host") private var host = "127.0.0.1"
    @AppStorage("port") private var port = 8765
    @State private var token = TokenStore.load()
    @State private var hostError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 8) {
                Image(systemName: "diamond.fill").foregroundStyle(Theme.accent)
                Text("NEXUS")
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .tracking(4)
                    .foregroundStyle(Theme.textPrimary)
            }

            field("MAC ADDRESS", text: $host, placeholder: "100.x.y.z or 127.0.0.1")
            field("PORT", text: Binding(get: { String(port) }, set: { port = Int($0) ?? 8765 }), placeholder: "8765")
            field("PAIRING TOKEN", text: $token, placeholder: "Nexus → Settings → Remote", secure: true)

            if let hostError {
                Text(hostError).font(.system(size: 12, design: .monospaced)).foregroundStyle(.red)
            }
            if case .failed(let message) = client.status {
                Text(message).font(.system(size: 12, design: .monospaced)).foregroundStyle(.red)
            }

            Button {
                TokenStore.save(token)
                connect()
            } label: {
                HStack {
                    if client.status == .connecting { ProgressView().tint(Theme.background) }
                    Text(client.status == .connecting ? "CONNECTING…" : "CONNECT")
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(Theme.background)
            }
            .disabled(token.isEmpty || host.isEmpty)

            Spacer()
        }
        .padding(24)
        .onAppear {
            if !token.isEmpty, client.status == .disconnected { connect() }
        }
    }

    /// The connection itself isn't encrypted; Tailscale's tunnel is. So the token
    /// is only ever sent to a Tailscale address (or this device, in the Simulator).
    private func connect() {
        let address = host.trimmingCharacters(in: .whitespaces).lowercased()
        guard Self.isPrivate(address) else {
            hostError = "Use your Mac's Tailscale address (100.x.y.z or name.ts.net)."
            return
        }
        hostError = nil
        client.connect(host: address, port: port, token: token)
    }

    private static func isPrivate(_ host: String) -> Bool {
        if host == "127.0.0.1" || host == "localhost" || host.hasSuffix(".ts.net") { return true }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        return parts.count == 4 && host.filter { $0 == "." }.count == 3 && parts[0] == 100 && (64...127).contains(parts[1])
    }

    private func field(_ label: String, text: Binding<String>, placeholder: String, secure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 10, design: .monospaced)).tracking(1).foregroundStyle(Theme.textDim)
            Group {
                if secure { SecureField(placeholder, text: text) } else { TextField(placeholder, text: text) }
            }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 15, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .padding(12)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.stroke, lineWidth: 1))
        }
    }
}
