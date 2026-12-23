import Foundation
import Network

/// A pairing request, never authorization to connect. The code is a secret.
public struct EddyPairingLink: Identifiable, Equatable, Hashable, Sendable {
    public let serverURL: String
    public let code: String
    public var id: String { "\(serverURL)#\(code)" }
    public var hostLabel: String { EddyProfileStore.hostLabel(from: serverURL) ?? serverURL }

    public init?(string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.removingPercentEncoding != nil, let url = URL(string: trimmed) else { return nil }
        self.init(url: url)
    }

    public init?(url: URL) {
        // Match the whole endpoint, including the absence of credentials and ports.
        let endpoint = url.absoluteString.prefix { $0 != "?" }.lowercased()
        guard endpoint == "eddy://pair" || endpoint == "eddy://pair/",
              let link = URLComponents(url: url, resolvingAgainstBaseURL: false),
              link.fragment == nil, let items = link.queryItems else { return nil }

        // Never choose between ambiguous duplicate parameters.
        let addresses = items.filter { $0.name == "url" }
        let codes = items.filter { $0.name == "code" }
        guard addresses.count == 1, codes.count == 1,
              let address = addresses.first?.value, let normalized = Self.origin(address),
              let code = codes.first?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !code.isEmpty, code.count <= 128,
              code.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        self.serverURL = normalized
        self.code = code
    }

    private static func origin(_ address: String) -> String? {
        guard let server = URLComponents(string: address),
              let scheme = server.scheme, ["http", "https"].contains(scheme.lowercased()),
              let host = server.encodedHost, !host.isEmpty, !host.contains("%"),
              server.user == nil, server.password == nil, server.query == nil, server.fragment == nil,
              server.percentEncodedPath == "" || server.percentEncodedPath == "/",
              EddyProfileStore.hostLabel(from: address) != nil else { return nil }

        // URLComponents.port is also nil for a dangling colon or an overflowing port.
        guard server.port != nil || server.string == "\(scheme)://\(host)\(server.path)" else { return nil }
        if host.hasPrefix("["), IPv6Address(String(host.dropFirst().dropLast())) == nil { return nil }
        return "\(scheme.lowercased())://\(host)" + (server.port.map { ":\($0)" } ?? "")
    }
}
