# Client 0.1.32

iPhone:
- Answer buttons: when an agent asks a question the hub can read (hub 0.1.26 or later), a panel shows one button per choice with its detail. A tap sends only that choice's key. A "Type something." choice sends its digit and opens the input box. The same rules as Android.

Android:
- Terminal row cache: each row draws from a cached display list found by what it shows, so a tmux scroll step records about 6 of 36 rows instead of all of them. Emulator draw time drops; the effect on the phone's GPU time is measured after this release.

Desktop clients: no change except the version number.
