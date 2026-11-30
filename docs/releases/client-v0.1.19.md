# Brain Hub desktop 0.1.19

- **The hub knows each app.** The macOS app and the Linux/Windows app send an `X-Brain-Client` header on their hub calls: the app kind, its version, the newest release it knows from its update check, the OS and the machine name. It carries no token and no path. Hub 0.1.20 and later show these apps on its new Clients page.

Builds: native universal macOS app, Linux (AppImage, deb, rpm) and Windows (msi, exe) desktop packages.
