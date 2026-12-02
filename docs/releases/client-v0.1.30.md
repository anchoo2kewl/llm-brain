# Client 0.1.30

Android:
- Send marks in the Reader: a sent message shows at once with ◷ Sending…, then ✓ Sent when the hub accepts it, then ✓✓ when the transcript has it (the real row replaces the local one). A failed send shows ✕ with the reason; tap for Retry or Edit. After 60 s without the transcript: "✓ Queued: the agent reads it after its current step". Messages stay across view switches and app pauses.
- Native terminal fixes: hardware Alt+Enter and dead keys (accents), a JSON null status is treated as missing, Reload during the first hub check shows the failure, and the "Not sent" note clears on connect.

iPhone and desktop clients: no change except the version number.
