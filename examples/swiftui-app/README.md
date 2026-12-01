# swiftui-app

A SwiftUI demo over `localaze-swift`, exercising every feature.

## Run it

Start the stub server first:

```
cd ../../contract/stub-server && dart run serve.dart
```

It listens on loopback only, which the Mac and the iOS simulator both reach as `localhost`.

Then, on macOS:

```
swift run LocalazeDemo
```

For iOS, open `Package.swift` in Xcode and run on a simulator or a device.

A physical device cannot reach the Mac's `localhost`, and the SDK sends the key over plain `http` only to `localhost`, `127.0.0.1`, `::1` and `10.0.2.2`. A device therefore needs the stub behind `https`: start it with `--host 0.0.0.0` (or `LOCALAZE_STUB_HOST=0.0.0.0`) behind a TLS proxy or tunnel, and pass that address as `LOCALAZE_BASE_URL`.

## Tests

```
swift test
```

12 tests drive `DemoModel` against a fake transport — no network, so they run in CI. They cover the generated accessors, locale switching, and every acceptance and refusal the Server section can set up.

## On a simulator

```
brew install xcodegen      # once
scripts/e2e-ios.sh         # the booted iOS simulator, or an iPhone it boots
```

`UITests/` drives the app itself on iOS, through its own URLSession transport, against the stub server, which the script starts. One run covers what a person would try: switch to Russian, take the `patch` and watch the wording change, then offer `retyped`, `major` and `down` and see each refused or failed while the screen keeps rendering. It also checks the Russian plural on the device.

XCUITest needs an app target, which a package cannot describe, so `project.yml` builds the same sources as an iOS app beside a UI-test target. XcodeGen generates `LocalazeDemo.xcodeproj` from it; the project is not checked in.

## Why it is a package, not an .xcodeproj

So `swift build` and `swift test` work from a terminal and in CI. Xcode opens `Package.swift` and runs it as an app just the same, and macOS sits alongside iOS in the platforms list so the whole thing compiles on a build machine — which is what let this app be verified rather than only written.

## What to try

Set the Server section to **`retyped`** and press Check for update.

It offers `1.0.2`, a patch. The policy accepts it. Every key is present. `inbox.unread` still declares a parameter called `count`. Only the *type* changed, `NUMBER` to `STRING` — and `Localaze.g.swift` has already promised every call site `inboxUnread(count: Int)`.

The SDK refuses the whole catalog and the Diagnostics section says why. A name-only signature check, which is what the first implementation did, takes it.

## `Localaze.g.swift` is generated

It is the real output of the Swift generator for the fixture release. `localaze/` holds the catalogs it wrote alongside; a real app adds that folder to its target for `LocalazeFileStorage`, while this demo configures no storage and renders from the compiled-in copies.

Regenerate from the stub server, exactly as an app would from production:

```
swift run --package-path ../.. localaze-generate \
    --key demo-key --version 1.0.0 --base-url http://localhost:8787 \
    --out Sources/LocalazeDemo/Localaze.g.swift --assets localaze
```

Or offline with `--manifest ../../contract/fixtures/manifest.json --catalogs ../../contract/fixtures/catalogs` in place of the key and URL. Both produce the same file, byte for byte.

Two things it demonstrates that are easy to miss:

- `inboxUnread(count:)` **requires** its count, because the message selects on it. Deleting the argument is a compile error.
- The Russian plural rule is Swift control flow, including the `i % 100 != 11` exclusion. No plural data ships, and Foundation's rules are not consulted — `LZ-56` rejects `.stringsdict` for exactly that reason.

## What this app changed in the SDK

`LocalazeUpdatePolicy` was `Equatable` but not `Hashable`, so it could not go in a SwiftUI `Picker`. Free to add, and the app found it on the first build.
