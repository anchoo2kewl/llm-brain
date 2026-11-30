# Brain Hub desktop 0.1.18

- **The chosen CLI is the CLI that starts.** After a new session starts, the macOS app checks which CLI the hub started. If it is not the CLI you chose, the app closes that session and shows an error. The app log records each start (CLI, machine, folder) and its result.
- **Copy Reference.** The session context menu in the macOS app has "Copy Reference". It copies one line, for example `Build fix (terminal 168 on my-laptop)`, that you can paste to an agent to name the session. When another hub holds the session, the line also names that hub.

Builds: native universal macOS app, Linux (AppImage, deb, rpm) and Windows (msi, exe) desktop packages.
