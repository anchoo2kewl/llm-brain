# Client 0.1.28

iPhone native terminal fixes:
- Leaving a session stops its address check and connection, so no hidden tmux client stays connected after Reload and close.
- A return to All terminal buttons goes back in the page history only for a page on the current hub address; after a network change it loads the page again.
- More > Back no longer opens an empty page.
- A session that closes and comes back during its first address check checks again and connects.

Android and desktop clients: no change except the version number.
