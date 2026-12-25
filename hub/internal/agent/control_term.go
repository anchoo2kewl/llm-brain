package agent

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"fmt"
	"path/filepath"
	"strings"

	"github.com/anchoo2kewl/llm-brain/hub/internal/store"
)

// TermReq is a new terminal from the hub's form.
type TermReq struct {
	Host, Provider, Cwd, Model, Prompt string
	WorktreeBase, WorktreeSlug         string
	Ask                                bool // approval prompts on, instead of every permission
	Profile                            string
}

// OpenTerminal records a terminal and queues its term_open. The folder is only checked for shape here; the
// host resolves it (and refuses one outside the home folder).
func (c *Control) OpenTerminal(ctx context.Context, r TermReq) (int64, error) {
	if !KnownTermProvider(r.Provider) {
		return 0, bad("pick Claude Code, Codex, Antigravity or a shell")
	}
	h, err := c.liveHost(ctx, r.Host)
	if err != nil {
		return 0, err
	}
	if r.Provider != "shell" && len(h.Providers) > 0 && !contains(h.Providers, r.Provider) {
		return 0, bad("%s isn't installed on %s", ProviderName(r.Provider), r.Host)
	}
	if r.Model != "" && !modelRe.MatchString(r.Model) {
		return 0, bad("bad model name %q", r.Model)
	}
	if r.Profile != "" {
		if r.Provider != "codex" && r.Provider != "claude" {
			return 0, bad("named profiles require Codex or Claude Code")
		}
		known := false
		for _, p := range c.S.AgentProfiles(ctx, r.Host) {
			known = known || p.Name == r.Profile
		}
		if !ValidProfile(r.Profile) || !known {
			return 0, bad("%s has no account %q", r.Host, r.Profile)
		}
	}
	cwd := strings.TrimSpace(r.Cwd)
	if cwd != "" {
		rest, tilde := strings.CutPrefix(cwd, "~")
		if tilde && rest != "" && !strings.HasPrefix(rest, "/") {
			return 0, bad("write the folder as an absolute path or ~/...")
		}
		p := cwd
		if tilde {
			p = "/home" + rest // shape check only; the host expands ~
		}
		if _, ok := cleanAbs(p); !ok {
			return 0, bad("write the folder as an absolute path or ~/..., without '..'")
		}
		cwd = strings.TrimRight(cwd, "/")
		if cwd == "" || cwd == "~" {
			cwd = "~"
		}
	}
	o := TermOpen{Provider: r.Provider, Cwd: cwd, Model: r.Model, Prompt: strings.TrimSpace(r.Prompt), Ask: r.Ask, Profile: r.Profile}
	if r.Provider == "claude" { // the hub picks the session id, so it knows which transcript is this terminal's
		o.SessionID = newUUID()
	}
	if r.WorktreeSlug != "" {
		if cwd == "" {
			return 0, bad("pick the repo to make the worktree from")
		}
		base := r.WorktreeBase
		if base == "" {
			base = "origin/main"
		}
		if !ValidSlug(r.WorktreeSlug) || !ValidRef(base) {
			return 0, bad("bad worktree name or base branch")
		}
		o.Worktree = &Worktree{Base: base, Slug: r.WorktreeSlug}
	}
	t := title(o.Prompt)
	if t == "" {
		switch {
		case o.Worktree != nil:
			t = o.Worktree.Slug
		case cwd != "":
			t = filepath.Base(cwd)
		default:
			t = "scratch"
		}
	}
	b, _ := json.Marshal(o)
	id, err := c.S.CreateTerminal(ctx, store.Terminal{Host: r.Host, Provider: r.Provider, Cwd: cwd, Model: r.Model, Title: t, SessionUUID: o.SessionID, Profile: r.Profile},
		store.Command{Host: r.Host, Kind: KindTermOpen, Payload: b})
	if err != nil {
		return 0, err
	}
	c.logf("agent: terminal %d: %s on %s in %q", id, r.Provider, r.Host, cwd)
	return id, nil
}

// KillTerminal queues a term_kill. With the host's agent offline the terminal is only marked ended: the
// tmux session, if it still exists, is listed again (and revived) by the next inventory.
func (c *Control) KillTerminal(ctx context.Context, id int64) error {
	t, err := c.S.Terminal(ctx, id)
	if err != nil {
		return err
	}
	if !t.Open() {
		return nil
	}
	opened, err := c.S.CancelQueuedTerm(ctx, id)
	if err != nil {
		return err
	}
	if opened { // no host had it yet: nothing to kill
		return c.S.SetTerminal(ctx, id, "ended", "", "")
	}
	if !c.HostLive(ctx, t.Host) {
		return bad("the agent on %s is offline; end it there with: tmux -L %s kill-session -t %s", t.Host, tmuxSocket, TmuxName(id))
	}
	_, err = c.S.QueueCommand(ctx, store.Command{Host: t.Host, Kind: KindTermKill, AgentID: id})
	return err
}

// RestartTerminal queues a term_restart: the host ends the terminal's CLI and starts it again in the same
// tmux, with the flags it was opened with. resume is the conversation to continue (the CLI's session id);
// empty starts afresh in the same folder. It returns the command's id.
func (c *Control) RestartTerminal(ctx context.Context, id int64, resume string) (int64, error) {
	t, err := c.S.Terminal(ctx, id)
	if err != nil {
		return 0, err
	}
	if t.Status != "live" {
		return 0, bad("this terminal isn't running")
	}
	if t.Provider == "shell" {
		return 0, bad("a shell has no CLI to restart")
	}
	if resume != "" && !uuidRe.MatchString(resume) {
		return 0, bad("bad session id")
	}
	if !c.HostLive(ctx, t.Host) {
		return 0, bad("the agent on %s is offline", t.Host)
	}
	o := TermOpen{Provider: t.Provider, Model: t.Model}
	if cmd, err := c.S.TermOpenCommand(ctx, id); err == nil {
		_ = json.Unmarshal(cmd.Payload, &o) // its flags (approvals on or off, the model)
	}
	o.Profile = t.Profile
	o.Provider, o.Prompt, o.Worktree, o.Cwd, o.Resume, o.Continue = t.Provider, "", nil, "", "", false
	switch {
	case resume != "":
		o.Resume = resume
	case t.Provider == "antigravity":
		o.Continue = true
	case t.Provider == "claude" && t.SessionUUID != "":
		// Nothing written under its id yet: start it again under the same id, so the hub still knows it.
		o.SessionID = t.SessionUUID
	}
	if o.Resume != "" {
		o.SessionID = ""
	}
	b, _ := json.Marshal(o)
	cid, err := c.S.QueueCommand(ctx, store.Command{Host: t.Host, Kind: KindTermRestart, AgentID: id, Payload: b})
	if err != nil {
		return 0, err
	}
	c.logf("agent: terminal %d: restarting %s on %s (resume %q)", id, t.Provider, t.Host, o.Resume)
	return cid, nil
}

// Attach queues a term_attach for the bridge the hub is holding open under token.
func (c *Control) Attach(ctx context.Context, t store.Terminal, token string, cols, rows int) (int64, error) {
	b, _ := json.Marshal(TermAttach{Token: token, Cols: cols, Rows: rows})
	return c.S.QueueCommand(ctx, store.Command{Host: t.Host, Kind: KindTermAttach, AgentID: t.ID, Payload: b})
}

// ReviewTerminal starts a read-only review session by provider of the terminal's folder.
func (c *Control) ReviewTerminal(ctx context.Context, id int64, provider string) (int64, error) {
	t, err := c.S.Terminal(ctx, id)
	if err != nil {
		return 0, err
	}
	if t.Status == "starting" || !filepath.IsAbs(t.Cwd) {
		return 0, bad("wait for the terminal to start")
	}
	if provider != "claude" && provider != "codex" {
		return 0, bad("reviews run on Claude or Codex")
	}
	if _, err := c.liveHost(ctx, t.Host); err != nil {
		return 0, err
	}
	tr := Turn{Provider: provider, Cwd: t.Cwd, Perm: PermPlan, Review: &Review{}, InHome: true}
	a := store.AgentSession{Host: t.Host, Cwd: t.Cwd, Provider: provider, Perm: PermPlan,
		Title: title(fmt.Sprintf("Review of terminal #%d: %s", id, t.Title))}
	rid, cid, err := c.S.CreateAgentSession(ctx, a, &store.Command{Host: t.Host, Kind: KindTurn, Payload: payload(tr)})
	if err != nil {
		return 0, err
	}
	c.logf("agent: queued command %d: %s reviews terminal %d as session %d", cid, provider, id, rid)
	return rid, nil
}

func contains(xs []string, x string) bool {
	for _, v := range xs {
		if v == x {
			return true
		}
	}
	return false
}

// QueueFile queues a file command for a live host.
func (c *Control) QueueFile(ctx context.Context, host, kind string, r FileReq) (int64, error) {
	if _, err := c.liveHost(ctx, host); err != nil {
		return 0, err
	}
	b, _ := json.Marshal(r)
	return c.S.QueueCommand(ctx, store.Command{Host: host, Kind: kind, Payload: b})
}

// newUUID is a random (v4) UUID.
func newUUID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}

// TitleSession queues a session_title for a Claude transcript on its Mac (hub terminal or not).
func (c *Control) TitleSession(ctx context.Context, x store.Session, title string) error {
	if x.Provider != "claude" || x.UUID == "" || x.Path == "" {
		return nil // only Claude transcripts carry a name of their own
	}
	if _, err := c.liveHost(ctx, x.Host); err != nil {
		return err
	}
	b, _ := json.Marshal(SessionTitle{Path: x.Path, UUID: x.UUID, Title: title})
	_, err := c.S.QueueCommand(ctx, store.Command{Host: x.Host, Kind: KindSessionTitle, Payload: b})
	return err
}
