# The iPhone app

`ios/` is a native SwiftUI app for iPhone and iPad (iOS 17 or later). It links `FlyyLinkKit` from `macos/` as a local Swift package, so packets, pairing, TLS and transfers are the same code the Mac runs. The app adds what iOS needs around it.

## What it does

- Pairs with Macs, PCs and TVs, with the code shown on both screens.
- Sends photos, files and links, and receives files, links and text. Received files go to FlyyLink's folder in the Files app ("On My iPhone > FlyyLink").
- Shows progress and resumes a file that stopped once the other device is back, also after iOS ends the app.
- FlyyDrop: sends to nearby phones and computers without pairing, and asks before taking theirs.
- Tells computers its battery, and shows theirs.
- Stays connected to several computers at once, with a switcher on the home screen.
- The Share extension sends from any app's share sheet.
- Links to a Windows PC over Bluetooth so the PC shows the iPhone's notifications.
- Works a computer as its touchpad (also full screen), keyboard, slide clicker and volume remote, over `flyylink.input` like Android.
- Is a remote for TVs running FlyyLink (`flyylink.remote`), and plays photos, videos and music on DLNA and Google Cast TVs (Play on TV).
- Sends its clipboard to computers with the system Paste button, and puts what computers copy on its clipboard.
- Lets computers browse and download its photos and videos (PhotoKit). Photos to view go as JPEG, downloads as the original.

## What iOS doesn't allow

- Reading the clipboard in the background, so sending it is always a tap. The Paste button reads it without the "Allow Paste" prompt.
- The hardware volume buttons, which the Android remote uses for volume and slides.
- Serving a file to a TV from the background, so Play on TV stops when FlyyLink leaves the screen.

## Finding computers without broadcasts

Android and computers find each other by broadcasting their identity over UDP. iOS only lets an app send or hear broadcasts with Apple's multicast entitlement (`com.apple.developer.networking.multicast`), which Apple grants on request. Until then, `UnicastAnnouncer` sends the same identity datagram straight to every address on the iPhone's local networks (Wi-Fi, and the hotspot it shares), up to 1024 addresses, every 15 seconds and on pull to refresh. Computers hear it on port 1716 as if it were a broadcast and connect back, as they always do. Paired computers are also announced to every 5 seconds and called directly at the address they were last seen (`KnownDevices`).

Broadcasts work too once Apple grants the entitlement (see below), and the sweep keeps running alongside them.

TVs are found the same way. Without the entitlement, `PhoneTvFinder` sends the SSDP search straight to each local address and finds Cast TVs through Bonjour (`NWBrowser`), which needs no entitlement. With it, the usual multicast searches in `TvFinder` run as well.

iOS asks for Local Network access the first time FlyyLink looks. If it is turned off, the home screen shows a card that opens Settings.

### Asking Apple for the multicast entitlement

The account holder of the Apple Developer account sends the request:

1. Sign in at <https://developer.apple.com/contact/request/networking-multicast>.
2. Name the app (FlyyLink, `com.toneflix.flyylink`) and say why it needs multicast, for example:

   > FlyyLink connects an iPhone to the user's own Mac, Windows PC and TV on the same Wi-Fi network. It finds them with the UDP broadcast discovery that our desktop and Android apps already use (port 1716), finds media-player TVs with SSDP (239.255.255.250:1900), and finds Google Cast TVs with mDNS. It only sends to and listens on the local network, and only while the app is open.

3. Apple answers by email, usually within a few days to a couple of weeks.

Once it is granted:

- In Certificates, Identifiers & Profiles, open the App ID `com.toneflix.flyylink` and turn on "Multicast Networking".
- For local builds, add this to `ios/Config/Local.xcconfig`:

  ```
  FLYYLINK_ENTITLEMENTS = FlyyLink/FlyyLink-Multicast.entitlements
  ```

- Release builds write their own `Local.xcconfig` in `.github/workflows/release.yml`, so add the same line there for TestFlight.

## Foreground only

iOS freezes apps soon after they leave the screen, and their sockets with them. When FlyyLink goes to the background it finishes any file that is moving (iOS gives it about 30 seconds), then closes every link. Coming back starts it again, and paired computers reconnect within a few seconds. A file that didn't finish resumes then.

The Share extension runs its own `LinkEngine` with the app's device id, certificate and announced capabilities (all in the App Group `group.com.toneflix.flyylink`), connects to the paired device it is sending to, and sends the files one after another. To the computer it is the same iPhone connecting again.

## What computers see

The identity lists only what the iPhone handles: each plugin declares what it accepts, sends and which phone `features` it provides (`PhonePlugin`), and the app announces their sum. Computers already show only the features a phone has on, and ring or ask for notifications only when the phone accepts those packets, so an iPhone gets files, links, FlyyDrop, battery, clipboard and photos and nothing it can't do.

## Notifications on a Windows PC

iOS gives no app access to other apps' notifications, but it shares them with paired Bluetooth accessories through Apple's Notification Center Service (ANCS). The Windows app advertises a Bluetooth LE service (`946c5117-124b-4939-8f61-9a03639850a4`) with a readable characteristic (`...a5`) holding `{"id", "name"}`. In Settings > Notifications on a PC, the iPhone finds it, connects with `CBConnectPeripheralOptionRequiresANCS`, and iOS bonds and asks to share notifications. `PcBluetoothLink` remembers the PC and keeps a pending connection, so iOS reconnects by itself whenever it is in range, also in the background. Calls and texts use classic Bluetooth once the iPhone is paired in Windows settings. Macs can't do this: macOS doesn't let apps act as an ANCS client for an iPhone.

## Building

```sh
cd ios
echo 'DEVELOPMENT_TEAM = YOUR_TEAM_ID' > Config/Local.xcconfig
./scripts/generate.sh   # XcodeGen, then pins packages to macos/Package.resolved
open FlyyLink.xcodeproj
```

`project.yml` is the source of truth; the Xcode project isn't committed. The app id is `com.toneflix.flyylink` and the extension's `com.toneflix.flyylink.share`, the same as the Mac app's, which App IDs allow.

CI compiles both targets for the simulator when `ios/` or `FlyyLinkKit` changes. Releases go to TestFlight; see [RELEASING.md](RELEASING.md).
