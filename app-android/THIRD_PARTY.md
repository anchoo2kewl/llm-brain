# Third-party code in the Android app

The APK contains these libraries. deps.sh downloads the prebuilt files and checks the SHA-256 of each one. The
repository contains none of their source.

| Library | Version | Licence | Source |
| --- | --- | --- | --- |
| Termux terminal-emulator | v0.118.3 | Apache License 2.0 | https://github.com/termux/termux-app/tree/v0.118.3/terminal-emulator |
| Termux terminal-view | v0.118.3 | Apache License 2.0 | https://github.com/termux/termux-app/tree/v0.118.3/terminal-view |
| OkHttp | 4.12.0 | Apache License 2.0 | https://github.com/square/okhttp |
| Okio (okio-jvm) | 3.6.0 | Apache License 2.0 | https://github.com/square/okio |
| Kotlin standard library | 2.1.0 | Apache License 2.0 | https://github.com/JetBrains/kotlin |
| JetBrains Mono Nerd Font | from the hub | SIL Open Font License 1.1 | assets/JetBrainsMono-OFL.txt in the APK |

The termux-app repository is GPLv3 only, with exceptions. Its LICENSE.md at v0.118.3 says that the terminal-view and
terminal-emulator libraries use the code of Terminal Emulator for Android (https://github.com/jackpal/Android-Terminal-Emulator),
which is released under the Apache License 2.0. The app uses only these two libraries, and only their classes:
`TerminalEmulator`, `TerminalOutput`, `TerminalSessionClient` and `TerminalRenderer`. It does not use
`TerminalSession` or `TerminalView`, and the APK has no native library and no resource from them.

The text of the Apache License 2.0: https://www.apache.org/licenses/LICENSE-2.0.txt
