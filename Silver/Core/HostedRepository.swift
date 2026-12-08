import Foundation

/// A repository on a web host such as GitHub, worked out from a remote's address.
public struct HostedRepository: Hashable, Sendable {
    public let host: String
    /// The owner and name, such as "owner/project". Hosts with nested groups keep every segment.
    public let path: String

    public init(host: String, path: String) {
        self.host = host
        self.path = path
    }

    public var isGitHub: Bool { host.localizedCaseInsensitiveContains("github") }
    public var webURL: URL { URL(string: "https://\(host)/\(path)")! }
    public var newIssueURL: URL { webURL.appendingPathComponent("issues/new") }

    public func treeURL(branch: String) -> URL { url("tree/" + Self.encode(branch)) }
    public func compareURL(branch: String) -> URL { url("compare/" + Self.encode(branch)) }
    public func pullRequestURL(base: String, head: String) -> URL {
        url("compare/" + Self.encode(base) + "..." + Self.encode(head) + "?expand=1")
    }

    private func url(_ suffix: String) -> URL { URL(string: webURL.absoluteString + "/" + suffix) ?? webURL }
    private static func encode(_ branch: String) -> String {
        branch.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#"))) ?? branch
    }

    /// Understands https, ssh and scp-style addresses. Local paths and file URLs have no host and return nil.
    public static func parse(_ remote: String) -> HostedRepository? {
        let address = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        var host: String
        var path: String
        if address.contains("://") {
            guard let components = URLComponents(string: address), let value = components.host, !value.isEmpty else { return nil }
            host = value
            path = components.path
        } else {
            // scp-like: [user@]host:owner/project.git
            guard let colon = address.firstIndex(of: ":") else { return nil }
            host = String(address[..<colon])
            if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
            path = String(address[address.index(after: colon)...])
            guard !host.isEmpty, !host.contains("/") else { return nil }
        }
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix(".git") { path = String(path.dropLast(4)) }
        guard path.split(separator: "/").count >= 2 else { return nil }
        return HostedRepository(host: host.lowercased(), path: path)
    }
}
