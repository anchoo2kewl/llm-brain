# Brain Hub on iPhone, iPad and Android

The phone apps show the hub's own web pages, which have a phone layout. You can read sessions, send messages
and use terminals, the same as in a browser on the tailnet. Each app adds a hub list, file upload, downloads
and a Reload button. The iPhone and iPad app also has its own session list (see below).

**There are no background notifications.** The apps do not use web push or the push services of Apple or Google.
If you need alerts, use the hub's Home Screen web app over HTTPS (see [Hub](hub.md#installable-app-and-push)).

## Before you start

1. Install Tailscale on the device and connect it to the tailnet of your hub.
2. Find your hub address, for example `http://your-mac.your-tailnet.ts.net:8787`.

> **Caution:** the hub has no login. Each person on your tailnet can read it and start sessions.

The apps open only loopback addresses, Tailscale addresses (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`) and `*.ts.net`
names. Other links open in the browser of the device. No hub address is built into the apps.

## Several addresses for one hub

A hub can have more than one address, for example its `*.ts.net` name and its Tailscale IP. Type them all in the
address field with spaces between them. To change a saved hub, type its new list. The new list replaces the old one.

The app asks each address when you open the hub, when you tap Reload, when you go back to the app and when a page
does not load. It starts with the fastest address that answers. It keeps that address while it answers. Then it
moves to another address that gives the same node name, and loads the same page again. It does not check while
you use a page, so tap Reload if a page stops. All addresses must pass the rules above: plain home network
addresses are not permitted.

A browser keeps page settings for each address. After a move, some settings of the hub page can be different.

### Hubs in your own iPhone build

To ship your hubs in your own copy of the IPA, add the file `Payload/BrainHub.app/hubs.txt` before you sign it.
Put one hub on each line, with spaces between its addresses. The app adds these hubs to the session list. It does
this once for each new content of the file. The release files contain no `hubs.txt`.

## The iPhone and iPad screens

The first screen lists the open sessions of all saved hubs. Sessions that need you come first, then the ones that
work, then the others. Child sessions stay folded under their parent. A hub that does not answer shows under
**Not connected**. Chips at the top show one machine only. **+** starts a session. The folder must be in your home
folder on that machine. The server button opens the hub list and each hub's own web pages.

A session always opens as a terminal. The screen shows a thin bar, the terminal and one row of keys. The bar has:

- **Sessions:** back to the list.
- A number: how many other sessions need you. Tap it to go to the next one.
- **Switch session:** any open session on any hub.
- **Reply:** the quick replies and a line to type or dictate.
- **More:** text size, all of the hub's own buttons (chat view, close, files), Reload and Back.

With the keyboard up, the app bar goes too. On a wide screen, such as an iPad, the list and the session show side
by side.

## Android

For your own copy, you can add `assets/hubs.txt` to the APK in the same way. Then align the APK again with
`zipalign` and sign it with your key.

1. Download `BrainHub-android-<version>.apk` from the release.
2. Open the file. If Android asks, permit this source to install apps.
3. Open **Brain Hub**, enter the hub address and tap **Open hub**.

The app is not from the Play Store, so Play Protect can show a warning. Android 10 or later is necessary.

## iPhone and iPad

The release has an **unsigned** file, `BrainHub-ios-<version>-unsigned.ipa`. iOS does not install it directly.
Use a sideload tool that signs it with your Apple ID, for example AltStore, SideStore or AltKeeper.
With a free Apple ID, the signature ends after 7 days, and one device permits 3 such apps. iOS 16 or later is
necessary.

## Build

The `mobile-build` workflow builds both apps. `client-release.yml` attaches them to each `client-v*` release.

| Task | Command |
|---|---|
| Test the iPhone rules (Swift compiler only) | `app-ios/test.sh` |
| Build the IPA (needs Xcode) | `app-ios/build.sh` |
| Test the Android rules (JDK only) | `app-android/test.sh` |
| Build the APK (needs the Android SDK) | `ALLOW_TEST_KEY=1 app-android/build.sh` |

The address rules are in these files, which must agree: `app-mac/Sources/BrainHubCore/HubURL.swift` and
`RoutePick.swift` (the iPhone app compiles both), `app-ios/Sources/LinkPolicy.swift` and
`app-android/src/app/llmbrain/hub/mobile/HubAddress.java`.

### Android release key

Android installs an update only when it has the same signature. The repository secrets
`ANDROID_KEYSTORE_BASE64` (a PKCS12 file, key name `brainhub`) and `ANDROID_KEYSTORE_PASSWORD` hold the key.
**Keep a copy of the key.** Without it, each user must remove the app and install it again.
