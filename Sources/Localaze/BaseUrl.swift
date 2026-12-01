/// Which base URLs the integration key may be sent to.
///
/// The key travels in a header on every request, and the catalogs it fetches
/// become the text an app shows. Over plain `http` anyone on the network path
/// reads the one and rewrites the other, so only `https` is accepted — except
/// for the hosts a developer runs a local stub on: `localhost`, `127.0.0.1`,
/// `::1`, and `10.0.2.2`, the host machine as the Android emulator sees it,
/// kept so every platform accepts the same set.
///
/// The generator applies the same rule (`baseUrlProblem` in
/// `LocalazeGenerator`); the two are separate modules, so the rule is written
/// in each.

import Foundation

enum LocalazeBaseUrl {
    static let loopback: Set<String> = ["localhost", "127.0.0.1", "::1", "10.0.2.2"]

    /// Nil when `baseUrl` may be used, otherwise why not.
    static func problem(_ baseUrl: String) -> String? {
        guard let components = URLComponents(string: baseUrl) else {
            return "baseUrl \"\(baseUrl)\" is not a URL"
        }
        let scheme = components.scheme?.lowercased()
        var host = components.host?.lowercased() ?? ""
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        guard !host.isEmpty, scheme == "https" || scheme == "http" else {
            return "baseUrl \"\(baseUrl)\" is not an http or https URL"
        }
        if scheme == "http" && !loopback.contains(host) {
            return "baseUrl \"\(baseUrl)\" must use https; plain http is allowed only for "
                + "localhost, 127.0.0.1, ::1 and 10.0.2.2"
        }
        return nil
    }
}
