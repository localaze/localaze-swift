/// The persistence seam.
///
/// Two separate concerns behind one protocol: reading the bundled asset that
/// shipped with the app, and reading or writing the cache that survives a
/// launch. They fail differently and are configured differently, so they are
/// separate methods rather than one keyed store.
///
/// See `contract/runtime-contract.md` sections 7 and 10.

import CryptoKit
import Foundation

/// Implementations must not throw. Anything unreadable is nil.
public protocol LocalazeStorage: Sendable {
    /// The catalog that shipped with the app, for `language`.
    ///
    /// Nil when there is no asset, or it cannot be read. A missing asset is not
    /// an error: the compiled-in copy is behind it, which is what lets the
    /// asset path be configurable without a typo becoming a blank screen.
    func readAsset(_ language: String) async -> String?

    /// A catalog written by an earlier run, under `key`.
    ///
    /// `key` is the language prefixed with a hash of the base URL and the API
    /// key — `3f2a9c0d1e4b5a6f-ru` — so a catalog cached by a staging build is
    /// never read by a production one. Treat it as an opaque name: it contains
    /// only lowercase hex, a hyphen and the language.
    func readCache(_ key: String) async -> String?

    /// Persists `body` under `key`, as `readCache` reads it. Returns false when
    /// it could not be written.
    ///
    /// False is not a failure worth stopping for — the update still applies for
    /// this session. It is reported so an app can tell "working, not persisted"
    /// from "working".
    func writeCache(_ key: String, _ body: String) async -> Bool
}

/// The cache key for `language` under `config`: the first 16 hex characters
/// of SHA-256(baseUrl + "\n" + apiKey), a hyphen, and the language.
///
/// Keyed by language alone, a catalog cached by a staging build was served to
/// a production build on the same device, and one cached against one server
/// was served after switching to another. Entries written before this existed
/// are simply never read again.
func localazeCacheKey(_ config: LocalazeConfig, _ language: String) -> String {
    var baseUrl = Substring(config.baseUrl)
    while baseUrl.hasSuffix("/") { baseUrl = baseUrl.dropLast() }
    let digest = SHA256.hash(data: Data((baseUrl + "\n" + config.apiKey).utf8))
    let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    return "\(hex)-\(language)"
}

/// Storage that has nothing and keeps nothing.
public struct LocalazeNoStorage: LocalazeStorage {
    public init() {}

    public func readAsset(_ language: String) async -> String? { nil }
    public func readCache(_ key: String) async -> String? { nil }
    public func writeCache(_ key: String, _ body: String) async -> Bool { false }
}
