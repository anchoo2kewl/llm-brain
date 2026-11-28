# Brain Hub on iPhone, iPad and Android

The phone apps show the hub's own web pages, which have a phone layout. You can read sessions, send messages
and use terminals, the same as in a browser on the tailnet. Each app adds a hub list, file upload, downloads
and a Reload button.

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
Put one hub on each line, with spaces between its addresses. The app adds these hubs and opens the first one. It
does this once for each new content of the file. The release files contain no `hubs.txt`.

## Text size and the keyboard (iPhone and iPad)

The app shows larger text than a browser. Use the two text size buttons in the top bar to change it. With the
keyboard up, the hub's bottom menu goes. A terminal page then keeps the terminal and one row of keys. The line to
send stays while you type in it. Close the keyboard to see all the buttons again.

## Android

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
