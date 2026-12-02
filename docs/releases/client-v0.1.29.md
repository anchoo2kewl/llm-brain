# Client 0.1.29

Android:
- Native terminal: the Termux terminal engine (prebuilt, pinned) draws the hub terminal stream in a Kotlin view. Momentum scroll, mouse wheel only when the program asks for it, pinch zoom, IME input, selection and copy, the key row (scrolls with an edge fade) and quick replies. The web view stays only for hub pages.
- More > Scroll speed shows frame time and scroll latency.
- Fixes: the input hint is "Message"; the bar subtitle fits at 384 dp; no mouse-report text in the terminal; a fold, unfold or turn clears the selection; Reload during a hub check runs when the check ends.
- CI emulator, before (web view) and after (native): p99 frame time 29-48 ms down to 16-18 ms at all three screen sizes.

iPhone and desktop clients: no change except the version number.
