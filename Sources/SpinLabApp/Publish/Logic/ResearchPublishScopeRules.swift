import Foundation
import SpinLabCore

/// Plain checks of the words an authorization is made of. A value that cannot be told safe is refused.
enum ResearchPublishScopeRules {
    /// A remote git URL or path. No option-like text, no sign-in part in an http(s) address (credentials stay in git's own helper).
    static func remoteProblem(_ remote: String) -> String? {
        if remote.isEmpty || remote.hasPrefix("-") || remote.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return "--remote must be one git remote address without spaces."
        }
        if remote.range(of: "^https?://[^/]*@", options: [.regularExpression, .caseInsensitive]) != nil {
            return "--remote may not contain a user name, password or token; let git's own credential helper hold it."
        }
        return nil
    }

    static func branchProblem(_ branch: String) -> String? {
        if branch.range(of: "^[A-Za-z0-9][A-Za-z0-9._/-]*$", options: .regularExpression) == nil || branch.contains("..") {
            return "--branch must be a plain branch name."
        }
        return nil
    }

    static func isLoopback(_ url: URL) -> Bool { ["127.0.0.1", "localhost", "::1"].contains(url.host ?? "") }

    /// https, or http for a local test site only; no credentials; a host.
    static func siteProblem(_ site: String) -> String? {
        guard let url = URL(string: site), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            return "--site must be a site address such as https://example.com/ (no sign-in details, query or fragment)."
        }
        if scheme == "https" || (scheme == "http" && isLoopback(url)) { return nil }
        return "--site must start with https:// (http:// is accepted only for a local test site)."
    }

    /// The local folder a remote names, when it names one (a path or file://); nil for a network address.
    static func localRemoteURL(_ remote: String) -> URL? {
        if remote.hasPrefix("/") { return URL(fileURLWithPath: remote) }
        if remote.hasPrefix("file://"), let url = URL(string: remote) { return URL(fileURLWithPath: url.path) }
        return nil
    }

    /// An isolated launch can use a repository, remote and site of its own folders only.
    static func isolationProblem(
        remote: String, site: String, webRepo: URL?, isolation: IsolatedLaunch.Configuration?
    ) -> String? {
        guard let isolation else { return nil }
        guard let local = localRemoteURL(remote), isolation.authorizes(local) else {
            return "Isolated test mode: the remote must be a repository inside the isolated folders."
        }
        if let webRepo, !isolation.authorizes(webRepo) { return "Isolated test mode: the web repository must be inside the isolated folders." }
        if let url = URL(string: site), !isLoopback(url) { return "Isolated test mode: the site must be a local test site." }
        return nil
    }
}
