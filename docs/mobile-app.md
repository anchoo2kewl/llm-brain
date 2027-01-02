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
names. The one exception is a [home network gateway](#home-network-gateway) address in your own iPhone build. Other links open in the browser of the device. No hub address is built into the apps.

## Several addresses for one hub

A hub can have more than one address, for example its `*.ts.net` name and its Tailscale IP. Type them all in the
address field with spaces between them. To change a saved hub, type its new list. The new list replaces the old one.

The app asks each address when you open the hub, when you tap Reload, when you go back to the app and when a page
does not load. It starts with the fastest address that answers. It keeps that address while it answers. Then it
moves to another address that gives the same node name, and loads the same page again. It does not check while
you use a page, so tap Reload if a page stops. All addresses must pass the rules above: plain home network
addresses are not permitted.

The iPhone and iPad app does more:

- It does not wait for each address. It uses the answers that arrive up to 0.7 seconds after the first good one.
- It checks again when the network of the device changes, and when the terminal loses its connection. After a
  change of network, or 30 seconds or more away, it also connects the terminal again. This takes about two seconds.
- The session list asks each hub on its own, so a hub that is down does not delay the others.

**At home:** Tailscale sends the traffic directly over your home network when it can. Do not make the hub listen
on that network: the hub has no login. If Tailscale on the device does not always connect, use the
[home network gateway](#home-network-gateway). If the app cannot connect at all, open Tailscale on the device first.

A browser keeps page settings for each address. After a move, some settings of the hub page can be different.

### Hubs in your own iPhone build

To ship your hubs in your own copy of the IPA, add the file `Payload/BrainHub.app/hubs.txt` before you sign it.
Put one hub on each line, with spaces between its addresses. The app adds these hubs to the session list. It does
this once for each new content of the file. The release files contain no `hubs.txt`.

## Home network gateway

`lan-gateway` is a small program that runs on the machine of the hub. It lets your own iPhone build reach that hub
on the home network when no Tailscale address answers. It does not change the hub. It is for macOS.

> **Caution:** a person who has the key of the gateway controls the terminals of that machine. Keep the key private.

The gateway:

- Listens only on the private IPv4 addresses of the wired and Wi-Fi interfaces, on port 8788.
- Uses TLS 1.3 with its own certificate. The app accepts only that certificate for these addresses.
- Asks for a 32-byte key with each request, also for files and the terminal's socket.
- Passes only the session list, the terminal page, a new session, a rename and typed text to the hub. Other hub
  pages, such as settings, memory and files, need Tailscale.
- Never sends the key to the hub, and never writes it to a log.

Tailscale stays first. The app uses a home network address only when no other address of that hub answers. The
session list then shows **home network, sessions only**. After a change of network, the app asks Tailscale again.

To set it up (Go is necessary):

1. Run `lan-gateway/install-macos.sh`. It builds the program and starts it as a login service.
2. Make the app's addresses. Give the `.local` name of the machine, and its home address if you want it:
   `~/.local/share/brain-lan-gateway/lan-gateway entry -names my-mac.local -out entry.txt`
3. Add the text of `entry.txt` to the end of that hub's line in the `hubs.txt` of your build. Then delete `entry.txt`.
4. Sign and install the app. When iOS asks about devices on your local network, tap **Allow**.

`entry.txt`, your `hubs.txt` and your IPA hold the key. Do not publish them. To change the key, delete
`~/.local/state/brain-lan-gateway/token`, install the service again and make a new build. To remove the gateway,
run `lan-gateway/install-macos.sh --remove`. The certificate lasts 820 days. To make a new one, delete
`identity.pem` in the same folder.

The Android app does not use the gateway.

## The iPhone and iPad screens

The first screen lists the open sessions of all saved hubs. Sessions that need you come first, then the ones that
work, then the others. Child sessions stay folded under their parent. A hub that does not answer shows under
**Not connected**. Each row shows the session's name and state, then the hub's session label: the account, the CLI
as a mark (CC Claude Code, CX Codex, AG Antigravity, >_ a shell) and the model. The last line shows the machine, the
folder and the branch. The number at the right is the part of the context in use. Chips at the top show one machine only. **+** starts a session. The folder must be in your home
folder on that machine. The server button opens the hub list and each hub's own web pages.

In the live terminal, tap the agent prompt. Press Return once or tap Send.
Select **Draft** to replace the prompt with a private editor. **Back** keeps the draft. **Resume draft** opens it again.
Each agent session opens in one conversation. Select **Show the terminal** for direct access. Select **Back to conversation** to return. Shell sessions open the terminal directly. Tap **Keys** to show the terminal keys and quick replies. Tap **Keys** again to hide them.
The row starts closed and closes when the on-screen keyboard opens. Tap the down arrow to hide the on-screen keyboard and keep your draft. The keyboard also closes after you send a message.
The bar has:

- **Sessions:** back to the list.
- A number: how many other sessions need you. Tap it to go to the next one.
- **Switch session:** any open session on any hub.
- **More:** text size, all of the hub's own buttons (chat view, close, files), **Write a draft**,
  Reload and Back.

**The input box** is a field of the device, so it takes text without a delay, with dictation. It sends through the
terminal's connection. For an agent, press Return or tap Send. Use Shift+Return for a new line. For a shell, Return runs
the command, and the app changes curly quotes and long dashes back to plain ones. The app removes control characters
from a text. If the terminal is not connected, your text stays in the box. If the connection gives no reply for six
seconds after a send, the app connects again. Check the screen before you send the same text again.

- **Keys:** Esc, arrows, Enter, Ctrl-C, Tab, Shift-Tab and Ctrl-D.
- **Lightning:** the replies `1`, `2`, `3`, `yes`, `no` and `continue`. Each one is sent with Enter.

Tap **Back** to return to the terminal prompt. On iOS, you can also select **More** and then **Back to terminal**.

The app is always dark, because agent CLIs print light text. It sets a least contrast for terminal text. All text
uses the JetBrains Mono font, as the desktop app does. The app gives the terminal page its own copy of the font,
so the page does not download 5 MB from the hub each time.

With the keyboard up, the app bar goes too. On a wide screen, such as an iPad, the list and the session show side
by side.

## Android

For your own copy, you can add `assets/hubs.txt` to the APK in the same way. Then align the APK again with
`zipalign` and sign it with your key.

1. Download `BrainHub-android-<version>.apk` from the release.
2. Open the file. If Android asks, permit this source to install apps.
3. Open **Brain Hub**, enter the hub address and tap **Open hub**.

The Android app shows the hub's own phone pages. It is always dark, so the hub pages and the terminal are dark too.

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
| Test the home network gateway | `cd lan-gateway && go test ./...` |
| Build the IPA (needs Xcode) | `app-ios/build.sh` |
| Take screenshots with a fake hub (needs Xcode) | `app-ios/screenshots.sh` |
| Test the Android rules (a JDK; `kotlin.sh` gets the Kotlin compiler) | `app-android/test.sh` |
| Build the APK (needs the Android SDK) | `ALLOW_TEST_KEY=1 app-android/build.sh` |

The address rules are in these files, which must agree: `app-mac/Sources/BrainHubCore/HubURL.swift` and
`RoutePick.swift` (the iPhone app compiles both, and `LanPins.swift` for the home network addresses), `app-ios/Sources/LinkPolicy.swift` and
`app-android/src/app/llmbrain/hub/mobile/HubAddress.kt`.

### Android release key

Android installs an update only when it has the same signature. The repository secrets
`ANDROID_KEYSTORE_BASE64` (a PKCS12 file, key name `brainhub`) and `ANDROID_KEYSTORE_PASSWORD` hold the key.
**Keep a copy of the key.** Without it, each user must remove the app and install it again.
