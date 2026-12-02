# FlyyLink for iPhone

The iPhone and iPad app. It speaks the same protocol as the Android app, so the Mac and Windows apps pair with it the same way.

- `FlyyLink`: the app (SwiftUI). `Model/AppModel.swift` owns everything; features are plugins in `Plugins`.
- `Shared`: code the app and the Share extension both use: the link engine, discovery, this device's identity and the theme.
- `Share`: the Share extension, which sends to paired devices even while the app is closed.
- The protocol itself is `macos/Sources/FlyyLinkKit`, linked as a local Swift package.

## Build and run

Needs a Mac with Xcode 16 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```sh
cd ios
echo 'DEVELOPMENT_TEAM = YOUR_TEAM_ID' > Config/Local.xcconfig
./scripts/generate.sh
open FlyyLink.xcodeproj
```

Pick your iPhone and press Run. Run `./scripts/generate.sh` again after adding or moving files; the project isn't committed.

## More

- [docs/IOS.md](../docs/IOS.md): how it finds computers, what it can and can't do on iOS, Apple entitlements.
- [docs/RELEASING.md](../docs/RELEASING.md): TestFlight and the App Store.
