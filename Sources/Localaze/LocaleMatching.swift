/// Choosing which of a release's languages to show.
///
/// A person arrives with the languages they would accept, most preferred
/// first: the device's settings, or a value the app stored for them. Every SDK
/// chooses between those and the release's languages by one rule, so one person
/// gets one language whichever platform asks.
///
/// See `contract/runtime-contract.md` section 13.

/// The first of `preferred` that the release carries, or `fallback`.
///
/// Each preferred tag, in order, is matched exactly, then by its language alone
/// (`ru-RU` takes `ru`), then by another region of that language (`pt` takes
/// `pt-BR`). The first tag to find a language gives the result, spelled as
/// `supported` spells it. Case, surrounding whitespace and `_` for `-` are
/// ignored, and a tag that matches nothing, however malformed, is passed over.
///
/// ```swift
/// matchLocale(["de", "ru_RU"], supported: Localaze.supportedLocales, fallback: Localaze.sourceLocale)  // "ru"
/// ```
///
/// With aliases, prefer ``makeLocaleMatcher(supported:fallback:aliases:onDiagnostic:)``:
/// this checks them, and reports any it cannot honour, on every call.
///
/// - Parameters:
///   - preferred: Language tags, most preferred first.
///   - supported: The languages the release carries, in the manifest's order:
///     the generated `Localaze.supportedLocales`.
///   - fallback: The result when nothing matches, usually `Localaze.sourceLocale`.
///   - aliases: The app's own codes for languages, such as `["AZE": "az"]` for a
///     value a database stores. Compared like tags, and only as whole values.
///   - onDiagnostic: Told about each alias whose language the release does not carry.
public func matchLocale(
    _ preferred: [String],
    supported: [String],
    fallback: String,
    aliases: [String: String] = [:],
    onDiagnostic: LocalazeDiagnostic? = nil
) -> String {
    makeLocaleMatcher(
        supported: supported, fallback: fallback, aliases: aliases, onDiagnostic: onDiagnostic
    )(preferred)
}

/// A matcher for one release's languages, for an app that matches often.
///
/// It chooses as ``matchLocale(_:supported:fallback:aliases:onDiagnostic:)``
/// does. Aliases are checked here, once: each one whose language matches
/// nothing in `supported`, exactly, by language or by another region, is
/// ignored and reported through `onDiagnostic` once, rather than on every match.
///
/// ```swift
/// let match = makeLocaleMatcher(
///     supported: Localaze.supportedLocales, fallback: Localaze.sourceLocale,
///     aliases: ["AZE": "az", "RUS": "ru"])
/// match(["aze"])  // "az"
/// ```
public func makeLocaleMatcher(
    supported: [String],
    fallback: String,
    aliases: [String: String] = [:],
    onDiagnostic: LocalazeDiagnostic? = nil
) -> @Sendable ([String]) -> String {
    let languages = LocaleLanguages(supported)
    let diagnostics = Diagnostics(onDiagnostic)

    // Sorted, so the diagnostics arrive in the same order on every run, and
    // when two names normalise alike the same one wins every time.
    var honoured: [NormalisedTag: String] = [:]
    for (name, target) in aliases.sorted(by: { $0.key < $1.key }) {
        // Stored as the language it finds rather than as the alias's own
        // value: matching is deterministic, so this is what steps 2 to 4 would
        // give for it on every call.
        if let match = languages.find(target) {
            honoured[NormalisedTag(name)] = match
        } else {
            diagnostics.report(
                "The alias \"\(name)\" names \"\(target)\", which matches no language this release carries")
        }
    }
    let aliased = honoured

    return { preferred in
        for tag in preferred {
            if let match = aliased[NormalisedTag(tag)] ?? languages.find(tag) {
                return match
            }
        }
        return fallback
    }
}

/// A tag as section 13 compares it: surrounding whitespace ignored, `_` read
/// as `-`, case ignored.
///
/// Held as Unicode scalars rather than a `String` because Swift's `==` treats
/// canonically equivalent spellings as equal — `é` as one scalar, or as `e` and
/// an accent — where the other SDKs compare code points. The lowercasing is the
/// standard library's, which follows Unicode's default mapping and no locale.
struct NormalisedTag: Hashable, Sendable {
    let scalars: [Unicode.Scalar]

    init(_ tag: String) {
        let all = tag.unicodeScalars
        let start = all.firstIndex { !$0.properties.isWhitespace } ?? all.endIndex
        let end = all.lastIndex { !$0.properties.isWhitespace }.map(all.index(after:)) ?? start
        let dashed = String(String.UnicodeScalarView(all[start..<end].map { $0 == "_" ? "-" : $0 }))
        self.scalars = Array(dashed.lowercased().unicodeScalars)
    }

    /// The first subtag: `az` for `az-Latn-AZ`, `ru` for `ru_RU.UTF-8`, and
    /// empty for a tag that starts with a separator.
    var language: NormalisedTag {
        NormalisedTag(scalars: Array(scalars.prefix { $0 != "-" }))
    }

    private init(scalars: [Unicode.Scalar]) {
        self.scalars = scalars
    }
}

/// The languages a release carries, ready to match against.
private struct LocaleLanguages: Sendable {
    /// In the release's order, which decides between siblings.
    private let supported: [(language: NormalisedTag, spelling: String)]

    private let byTag: [NormalisedTag: String]

    init(_ supported: [String]) {
        self.supported = supported.map { (NormalisedTag($0).language, $0) }
        // Should two spellings normalise alike, the later one is kept, as the
        // JavaScript SDK's map keeps it.
        self.byTag = Dictionary(
            supported.map { (NormalisedTag($0), $0) }, uniquingKeysWith: { _, later in later })
    }

    /// Steps 2 to 4: exact, language, sibling. Nil when none finds one.
    func find(_ tag: String) -> String? {
        let normalised = NormalisedTag(tag)
        let language = normalised.language
        return byTag[normalised]
            ?? byTag[language]
            ?? supported.first(where: { $0.language == language })?.spelling
    }
}
