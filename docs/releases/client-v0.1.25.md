# Client 0.1.25

Phone apps (iOS and Android).

- New Reader mode: a live session shows as a native list with prompts, answers with rendered Markdown, and tool calls on one line that open on a tap. It opens at the newest output, follows new output while at the bottom, and keeps its place after a scroll up.
- The Reader is the default. One button switches between Terminal and Reader, and the app remembers the choice for all sessions on the device.
- The input box and the edge swipe back work in both views.
- The apps read GET /api/sessions/{id}/messages (hub 0.1.25). With an older hub they use the hub's chat page.

Desktop clients: no change except the version number.
