# Client 0.1.33

iPhone:
- Reader bubbles: a message that is still sending never matches an old row with the same text, so an old row does not remove it. A failed send keeps its bubble and its Retry button. An accepted message takes its place after the newest prompt that matches it.
- One sanitize rule (TerminalWire.cleaned) removes control characters from typed text and from Reader echo text.
- Answer buttons: the same question asked again (a new needs_owner_since) shows its buttons again.

Android:
- Terminal row cache: the cache keys are in TerminalRowStore, with JVM tests. A smaller row limit (for example when the keyboard opens) frees the oldest rows at once. Less memory is allocated for each row.
- Answer buttons: a test for the question identity.

Desktop clients: no change except the version number.
