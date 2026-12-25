# Brain Hub

Run coding agents on your own machines. Follow their work from a browser, desktop or phone. Use TaskAI to share selected work with a project.

[Downloads and setup](https://taskai.cc/brain-hub) · [Installation guide](docs/getting-started.md) · [Reference manuals](docs/README.md)

## Feature guide

The guide covers release builds. The source snapshot and older app downloads can have fewer controls. Use a trusted private network.

For threads, install [Hub 0.1.49](https://github.com/anchoo2kewl/llm-brain/releases/tag/hub-v0.1.49) and the [Mac 0.1.40 preview](https://github.com/anchoo2kewl/llm-brain/releases/tag/mac-threads-v0.1.40). The preview has an ad hoc signature. Apple has not notarized it.

### Connect a computer or phone

- **Run the server.** Install Hub on the computer that runs your tools. Sign in to each CLI there. Keep that computer awake while an agent works.
- **Connect a client.** On the same computer, open http://127.0.0.1:8787. On another device, add the server’s private address and port in Hubs. Use a trusted private network. Anyone who can reach an unprotected Hub could read transcripts or run commands.
- **Use several machines.** Give each Hub a name. Use the Hub switcher to change servers. Connect your own Hubs as peers to see remote sessions and move work. A phone can disconnect while the host continues.
- **Choose your client.** Use the browser or the macOS, Windows, Linux, Android, iPhone or iPad app. Controls differ by platform. Use the web settings for server administration.

### Start and follow a session

- **New terminal.** Choose a host, folder, account profile and CLI. Select Claude Code, Codex, Antigravity (agy) or a shell. Choose a category for a project lock. An unlocked profile lets you leave the category blank.
- **Switch tools.** Exit one CLI and launch another in the same terminal. Hub follows the active CLI and clears the previous model label. Allow a few seconds on a local Hub. The new CLI has its own conversation.
- **Read and reply.** Use Terminal for the live screen and Chat for the transcript. Scroll up for older messages. Send a prompt, queue a follow-up or answer a permission request. On Mac, Control–Enter sends immediately.
- **Find work.** Check the inbox for questions, then open the session that needs you. Search history for a phrase, rename a session or copy its reference. Use notifications to return to a waiting agent.

### Work in parallel with threads

- **New Thread.** In Mac 0.1.40 with Hub 0.1.39, right-click a live session. Choose New Thread, select a CLI and give the task a name. By default, the child starts an empty conversation in the same folder, profile and category.
- **Fork Conversation.** Choose this action to explore another solution with a copy of the conversation. Hub requires an exact Claude Code or Codex conversation ID. If Hub cannot verify it, start a fresh thread.
- **Avoid file conflicts.** A thread has its own conversation. Both threads can edit the same files. For example, ask one to investigate a failed test while the other writes the fix. For independent edits, select **Use a new Git worktree and branch** when you create a thread. The new branch starts at the last commit. It excludes uncommitted changes.
- **Follow the group.** Expand the parent to see children and their status. Choose Go to Parent to return, or Make Standalone to detach a child. Rename a thread or open it in another window. Agents can also start children, send messages, wait for results and report back.
- **Keep your place.** Select Open in background to keep the current thread on screen. Pin Thread keeps a group at the top of its machine on this Mac. Active Threads First puts groups that need you above groups that are working.

### Pause, move or continue work

- **Pause a tree.** On Mac, right-click and choose Pause Session and Children. Hub stops supervised CLI processes and linked children. A warning means Hub could not confirm every stop. Check the host and retry. Detached jobs and requests already sent to external services may continue.
- **Resume.** Type a reply in the parent terminal or choose Resume Session and Children. A child you paused separately stays paused. Resume that child separately.
- **Move or clone.** Move transfers a supported conversation to another host or account. Hub checks the destination before it ends the source. Clone keeps the source open. Check the destination folder and CLI login first.
- **Hand off or end.** Use a handoff to give a successor the current goal and progress. Closing a client leaves the session on the host. End Terminal stops it. Check which children you want to keep before ending a tree.

### Separate projects and share lessons

- **Categories.** In Settings, create a category for each project. Pin a named account profile when all its sessions must stay in one category. A conflicting prompt can trigger a block. Categories guide agents and scope memory. They do not isolate files or operating system permissions.
- **Private memory.** Save a decision, lesson, runbook or handoff. Search earlier work before you repeat an investigation. Check the category of imported memories. Keep mixed or uncertain items private until you review them.
- **Join a team.** Each member creates their own TaskAI API key and adds it in Hub Settings. Open Categories, select the category and link the same TaskAI project. Check Connected Hubs for the member name, Hub name and last check-in.
- **Publish a lesson.** Review the title and body before you share a memory or skill. Active project members can read the published copy. Automatic fix summaries are optional. Raw terminal sessions stay out of the team feed. Unlinking leaves previously published copies in TaskAI.
- **Team mailbox.** In a linked category, agents can check their own work, recent project activity and messages. Address a reply to a specific agent. All active project members can read it. Keep secrets and customer data out of messages.

### Manage skills, connections and secrets

- **Skills and rules.** Use Settings to manage agent instructions, reusable skills and MCP servers across your own Hubs. Share selected skills with a project. Review tool permissions before you enable a server.
- **TaskAI integration.** Connect the TaskAI MCP server to work with tasks, comments and wiki pages. Encrypted settings sync between your devices is separate from project content that teammates can read.
- **Owner vault.** Use `hub secret init` once on the vault host. Link only your own trusted Hubs. Use `hub secret list` to check names and versions. The encrypted Hub vault is separate from TaskAI and project membership.
- **Use a secret.** Pipe the value into `hub secret put NAME VERSION`. Use `hub secret run NAME -- PROGRAM` to pass it to a trusted program through standard input. Agents with access to your user account can use these secrets. Never put a value in a prompt, argument or team post.

### Inspect work and automate reviews

- **Files and workspace.** Open the file browser and editor to inspect changes next to a terminal. Check the active folder and branch before you save. Use search to find earlier decisions and related sessions.
- **Tasks and chats.** Track a task, discuss it in a model chat or start an agent session. Save frequently used instructions in the prompt library. Configure accounts and models for the work each agent performs.
- **Fleet and review.** Configure repositories and assignment rules to send issues to a worker queue. Inspect progress, pause the queue or retry a failed job. Configure independent reviews and check the findings, tests and approval requirements before a merge.
- **Insights and alerts.** Use activity maps to see when agents work. Inspect usage, account limits and session history. Set up supported notifications, Slack or Telegram connections for questions and status updates.

### Update and troubleshoot

- **Update one CLI.** On Mac, right-click a managed terminal and choose the update action for its CLI. Hub checks the installed version and waits for a completed turn. It needs a verified conversation to reopen. Check Settings → Updates if the action fails.
- **Update Hub.** Open the server’s web interface and select Settings → Updates. Check the server version, enable automatic updates or start an update while idle. Use Restart to Update in the Mac client to load a new app version.
- **Check a connection.** If the client cannot connect, confirm the host is awake and the private network is connected. Open the same address in a browser. Check the port, server version and host status before you reinstall.

## Building blocks

| Block | What it does, and why |
| --- | --- |
| [Shared memory](docs/memory.md) | Short lessons (fact, decision, gotcha, runbook, handoff) scoped to a repo, issue or folder. Every session starts with the top ones, so agents stop relearning. Secrets are refused at write. |
| [Memory replication](docs/memory.md#between-hubs) | Each Hub pulls the memories written on its peers every minute over the cluster mesh. There is no distributed database: an offline laptop keeps writing to its own Hub and catches up later. |
| [TaskAI and team memory](docs/memory.md#taskai) | Use your own TaskAI key to connect. Select a project before you publish team lessons. |
| [Hive](docs/hive.md) | Skills, rules, agents and MCP servers stored once in the Hub, copied across the cluster and linked into Claude Code, Codex and Antigravity. |
| [Graphify](https://github.com/Graphify-Labs/graphify) | A local code graph. The hive rule says: query the graph first in every repo, build it if missing. The daily tool update keeps Graphify and its skill current. |
| [Ponytail](https://github.com/DietrichGebert/ponytail) | Hive rule and skills: the lazy senior dev, the smallest complete change that reuses what exists. |
| [pstack](https://github.com/backnotprop/pstack) | Hive skills and agents for rigorous AI-assisted engineering. |
| [Cursor team kit](https://github.com/cursor/plugins/tree/main/cursor-team-kit) | Hive skills: thermo-nuclear code quality review, deslop, fix-ci, loop-on-ci, verify-this and more. |
| [Design review](docs/hive.md#rules) | Hive rule: a good change removes moving parts; flags missed simplifications, special cases and wrong layers. |
| [Quality gate](docs/hive.md#rules) | Hive rule: read the instructions and memory, map with Graphify, make a small tested change, cross-review, report honestly. |
| [Cross-review](docs/hive.md#cross-review) | Each CLI's change is reviewed by the other two CLIs plus the OpenAI API and Jev, all read-only and in parallel. |
| [Issue fleet](docs/fleet.md) | Claims issues assigned to you, implements them, opens PRs and follows them through review and CI. |
| [PR review](docs/pr-review.md) | Reviews the PRs that ask for you, once per head commit. Agents comment only; they never approve. |
| [Review rule modules](docs/pr-review.md#rule-modules) | Security (OWASP), performance, open-code-review, multi-tenancy, migrations, contracts, plus your own. |
| [Entropy Score](docs/slop-score.md) | A 0-100 score of how hard a PR is to understand, trust and maintain, posted on every review. Called AI Slop Score in this repo's `bin/slop-score`. |
| [Agent PR policy](docs/agent-pr-policy.md) | `agent:assisted`, `agent:author:<provider>` and `agent:pr-open` labels; advisory comments only. |
| [LLM roles and gateway](docs/llm-roles-and-gateway.md) | A different LLM reviews the implementer's work. One gateway shares your subscriptions, personal accounts first. |
| [Terminals and Workspace](docs/hub-terminals.md) | Claude Code, Codex, Antigravity (`agy`) or a shell in tmux, live in the browser and the apps, many at once. In the Mac app, Ctrl+Enter sends now in every agent CLI. |
| [Hub](docs/hub.md) | Inbox, Now, History, [search](docs/hub-search.md), [insights](docs/hub-insights.md), [tasks and chats](docs/hub-tasks-and-chats.md), [files and editor](docs/hub-files-and-editor.md). |
| [Desktop app](docs/desktop-app.md) | macOS ([native](docs/mac-app.md)), Linux and Windows clients: live terminals, hub switcher, quick search, notifications, restart to update. One look on every system: [design spec](docs/design.md). |
| [MCP control](docs/mcp.md) | Manage hubs, sessions, moves, clones and memory from any MCP client. |
| [Tool updates](docs/hub.md#tool-updates) | A daily job updates Homebrew, Claude Code, Codex, Antigravity, gh, open-code-review and Graphify on every machine. The Hub [updates itself](docs/hub-auto-updates.md) from `hub-v*` releases. |
| [Team chat](docs/chat.md) | Reads Slack; a trusted teammate's note about an issue reaches its worker. |
| [Jev](docs/jev.md) | Typed yes/no decisions from any agent. |

The Hub service ships as signed `hub-v*` [release binaries](https://github.com/anchoo2kewl/llm-brain/releases). Memory replication, the hive, MCP install and the Graphify update are in those binaries (0.1.6 to 0.1.8); the `hub/` folder here is an older snapshot of its source.

## Quick start on Apple silicon

[Download the Mac DMG](https://taskai.cc/api/brain-hub/latest/hub-mac-dmg) for macOS 14 or later. Read the [access warning and install steps](docs/getting-started.md) before you start the server.

## Build from source with the fleet tools

```sh
git clone https://github.com/anchoo2kewl/llm-brain ~/projects/llm-brain
mkdir -p ~/projects/llm-brain-overlay
cp -R ~/projects/llm-brain/examples/overlay/. ~/projects/llm-brain-overlay/
$EDITOR ~/projects/llm-brain-overlay/config.yaml   # who you are, who hands you work, which repos
~/projects/llm-brain/bootstrap.sh                  # tools, hub (from hub/), fleet loop
```

The source snapshot can lag behind the release. Use the [released server](https://github.com/anchoo2kewl/llm-brain/releases) and [update instructions](docs/hub-auto-updates.md) for the current features.

Open `http://<this-machine>:8787`. Details: [Getting started](docs/getting-started.md). Every doc: [docs/](docs/README.md).

## Caveats

- The Hub has no login. Its ship, agent, memory and session-control endpoints accept only loopback and Tailscale addresses. Anyone on your tailnet can read transcripts and start sessions, so keep it on a tailnet you control.
- Routing subscription logins through a proxy may not be covered by your provider's terms. Keep work data on work accounts if your employer requires it.

## License

MIT. See [LICENSE](LICENSE).
