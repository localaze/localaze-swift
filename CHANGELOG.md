# Changelog

Versions follow `contract/RELEASING.md`: the Dart, Swift and Kotlin packages release together, at the same version.

## 0.4.0 — 2026-12-07

- `matchLocale` follows the contract's rule for choosing a locale (section 13): each preferred tag, in order, is matched exactly, then by its language alone (`ru-RU` takes `ru`), then by another region of that language (`pt` takes `pt-BR`), ignoring case and surrounding whitespace and reading `_` as `-`. The result is spelled as the release spells it, the fallback when nothing matches, and no input traps. Until now an app passed `forLocale` a language of its own choosing.
- Aliases map an app's own codes to languages, such as `["AZE": "az"]` for a value stored in a database: `matchLocale(tags, supported:fallback:aliases:)`, or `makeLocaleMatcher(supported:fallback:aliases:onDiagnostic:)` to check them once and match many times. An alias whose language the release does not carry is ignored and reported through `onDiagnostic`, once.
- The conformance suite counts the contract's cases that bind this runtime, so a case added to the contract fails the suite until it is implemented here.

## 0.3.0 — 2026-12-01

Security fixes from the scan of 2026-12-01. Nothing changes for an app that uses `https://localaze.com` and a key, except that each update request now names the version it fetches.

- A plain `http` base URL is a configuration error, reported through `onDiagnostic` when the runtime is constructed; no request is sent, and every update returns `.failed` naming the URL. `http` is accepted only for `localhost`, `127.0.0.1`, `::1` and `10.0.2.2`.
- An update fetches the catalog pinned to the version the update policy accepted (`&version=`), and refuses a catalog whose `version` differs or is missing, naming both versions.
- Cached catalogs are keyed by the first 16 hex characters of SHA-256(baseUrl + "\n" + apiKey), with a trailing `/` removed from the base URL, and the language, so a staging catalog is never read by a production build. `LocalazeStorage.readCache` and `writeCache` take that key in place of the language; a custom storage should use it as an opaque name. Catalogs cached by 0.2.1 are not read again, and `LocalazeFileStorage` deletes them on the next write.
- A cached catalog older than the bundled one, after an app upgrade, is dropped and reported, and so is one whose version does not parse.
- `LocalazeUrlSessionTransport`: the timeout covers the whole request, body included; bodies are capped at 5 MiB; a redirect to another origin fails instead of resending the key, while a same-origin one is followed up to five times.
- `LocalazeConfig`'s description, debug description and mirror mask the API key.
- `localaze-generate`: language codes must match the platform's pattern, `^[a-z]{2}(-[A-Za-z0-9]{2,8})*$`, which the error names, and every catalog path must resolve inside `--assets`; generation fails otherwise. It also fails when `sourceLanguage` is not among `languages`, and when `--base-url` is plain `http` other than the hosts above. Its requests have the same bounds as the transport, with a 30-second timeout.
- `localaze-generate`: the key is read from `LOCALAZE_KEY`; `--key` wins when both are set.
- `localaze-generate`: generated string literals escape the bidi and invisible characters U+202A–U+202E, U+2066–U+2069 and U+200B–U+200F, and comments drop them.
- The conformance suite covers the contract's new cases, each in a test named after its id.
- CI and release pin every GitHub action by commit.

## 0.2.1 — 2026-12-01

- The README is the package's page on GitHub and the Swift Package Index: what it is for, a recording of Localaze at work, install and a first use. No code changes.

## 0.2.0 — 2026-12-01

First public release. The first version is 0.2.0 on every platform, because `localaze` on pub.dev already has an unrelated 0.1.0.

- `Localaze`: the runtime. Fetches, caches and applies catalogs under an update policy and a names-and-types signature check, renders messages, and never throws. `LocalazeNumber` is what a generated `NUMBER` parameter accepts.
- `localaze-generate`: typed accessors and catalogs from a published release, per `contract/generator-contract.md`. The generated file is checked in.
