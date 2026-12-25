package agent

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/creack/pty"

	"github.com/anchoo2kewl/llm-brain/hub/internal/store"
)

// Terminals: an interactive CLI (claude, codex, agy, or a login shell) in a tmux session on this host,
// with no approvals and no sandbox. tmux keeps it running when the browser, the hub or this agent goes away;
// anyone on the Mac can attach with AttachCommand. The hub queues three commands:
//
//	term_open    make the tmux session in the folder and start the CLI in a login shell
//	term_attach  run `tmux attach` under a pty and dial the hub's websocket with the token; the hub pairs it
//	             with the browser. Binary frames are terminal bytes both ways; text frames are JSON control
//	             ({"t":"resize","cols":..,"rows":..}).
//	term_kill    end the tmux session
//
// The tmux server runs on its own socket (-L llm-brain) with its own config, so it never touches the
// person's own tmux.

var uuidRe = regexp.MustCompile(`^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)

const (
	KindSessionTitle = "session_title" // name a Claude transcript (any session on this Mac, hub or not)
	KindTermOpen     = "term_open"
	KindTermAttach   = "term_attach"
	KindTermKill     = "term_kill"
	KindTermSend     = "term_send"    // type text and/or press keys (tmux send-keys)
	KindTermCapture  = "term_capture" // the screen (and some scrollback) as text
	KindTermRestart  = "term_restart" // end a frozen CLI and start it again in the same tmux (stuck.go)
)

// TermSend is a term_send payload: Text is typed literally, then each of Keys is pressed (tmux key names:
// Enter, Escape, Up, Down, Tab, BTab, C-c, …).
type TermSend struct {
	Text string   `json:"text,omitempty"`
	Keys []string `json:"keys,omitempty"`
}

// TermCapture is a term_capture payload: how many lines of scrollback to include above the screen.
type TermCapture struct {
	Scrollback int `json:"scrollback,omitempty"`
}

var tmuxKeyRe = regexp.MustCompile(`^([CMS]-)*([A-Za-z0-9]|Enter|Escape|Up|Down|Left|Right|Tab|BTab|Space|BSpace|Home|End|PPage|NPage|DC|IC|F[0-9]{1,2})$`)

// termSend types into a terminal, for the hub's API (an agent driving a session).
func (e *Executor) termSend(ctx context.Context, c store.Command) {
	var r TermSend
	if err := json.Unmarshal(c.Payload, &r); err != nil {
		e.report(ctx, c.ID, Report{Status: "failed", Error: "bad payload"})
		return
	}
	for _, k := range r.Keys {
		if !tmuxKeyRe.MatchString(k) {
			e.report(ctx, c.ID, Report{Status: "failed", Error: fmt.Sprintf("unknown key %q", k)})
			return
		}
	}
	t, err := e.tmux()
	if err != nil {
		e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()})
		return
	}
	name := "=" + TmuxName(c.AgentID) + ":"
	if r.Text != "" {
		if err := t.typeText(ctx, c.AgentID, fmt.Sprint("hub-send-", c.ID), r.Text, len(r.Keys) > 0); err != nil {
			e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()})
			return
		}
	}
	for _, k := range r.Keys {
		if _, err := t.run(ctx, "send-keys", "-t", name, k); err != nil {
			e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()})
			return
		}
	}
	e.report(ctx, c.ID, Report{Status: "done"})
}

// pasteOver: longer or multi-line text is pasted, not typed. Typed fast, a CLI takes a long text for a paste
// in pieces and keeps only the last one (Claude Code), and a newline may submit early.
const pasteOver = 200

// typeText puts text into the terminal's input. A long or multi-line text goes in as one bracketed paste
// (one piece for the CLI, a newline does not submit); before keys are pressed (check), it waits until the
// screen shows the text or the CLI's paste placeholder, so Enter never sends half of it.
func (t tmux) typeText(ctx context.Context, id int64, buf, text string, check bool) error {
	name := "=" + TmuxName(id) + ":"
	if len(text) <= pasteOver && !strings.ContainsAny(text, "\r\n") {
		_, err := t.run(ctx, "send-keys", "-t", name, "-l", "--", text)
		return err
	}
	before, err := t.capture(ctx, id, 0)
	if err != nil {
		return err
	}
	// tmux turns each \n into \r as it pastes: a \r\n would become two line breaks.
	if _, err := t.runIn(ctx, strings.ReplaceAll(text, "\r\n", "\n"), "load-buffer", "-b", buf, "-"); err != nil {
		return err
	}
	if _, err := t.run(ctx, "paste-buffer", "-p", "-d", "-b", buf, "-t", name); err != nil {
		_, _ = t.run(ctx, "delete-buffer", "-b", buf)
		return err
	}
	if !check {
		return nil
	}
	for end := time.Now().Add(5 * time.Second); ; {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(150 * time.Millisecond):
		}
		after, err := t.capture(ctx, id, 0)
		if err != nil {
			return err
		}
		if pasteShown(before, after, text) {
			break
		}
		if time.Now().After(end) {
			return errors.New("the text did not show in the input within 5 s, so no key was pressed; it may be in the input: check the screen before sending again")
		}
	}
	select { // the CLI is still taking the paste in when it draws it
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(300 * time.Millisecond):
	}
	return nil
}

// pasteShown tells if the screen went from before to after by showing text: a new paste placeholder (Claude
// Code "[Pasted text #2]", Codex "[Pasted Content 1454 chars]"), or the end of the text on the lines that
// changed. Spaces and box borders are ignored, as the input wraps and indents; only the text's last line is
// looked for, as a shell draws a prompt before each line.
func pasteShown(before, after, text string) bool {
	if strings.Count(after, "[Pasted") > strings.Count(before, "[Pasted") {
		return true
	}
	old := map[string]int{} // counted, as the input may repeat a line already on screen ("}")
	for _, l := range strings.Split(before, "\n") {
		old[l]++
	}
	var changed []string // what scrolled in or was redrawn; an older copy of the same end may scroll away
	for _, l := range strings.Split(after, "\n") {
		if old[l] > 0 {
			old[l]--
		} else {
			changed = append(changed, l)
		}
	}
	for _, l := range changed {
		if strings.Contains(l, "[Pasted") {
			return true
		}
	}
	var tail []rune // the last lines, enough of them that a short one ("}") is not found by chance
	lines := strings.FieldsFunc(text, func(r rune) bool { return r == '\n' || r == '\r' })
	for i := len(lines) - 1; i >= 0 && len(tail) < 8; i-- {
		tail = append([]rune(squash(lines[i])), tail...)
	}
	if len(tail) == 0 {
		return len(changed) > 0 // only spaces and borders: any change will do
	}
	if len(tail) > 24 {
		tail = tail[len(tail)-24:]
	}
	return strings.Contains(squash(strings.Join(changed, "\n")), string(tail))
}

// squash drops spaces and input box borders.
func squash(s string) string {
	return strings.Map(func(r rune) rune {
		if r == '│' || r == '┃' || r == '|' {
			return -1
		}
		return r
	}, strings.Join(strings.Fields(s), ""))
}

// termCapture returns the terminal's screen as plain text.
func (e *Executor) termCapture(ctx context.Context, c store.Command) {
	var r TermCapture
	_ = json.Unmarshal(c.Payload, &r)
	if r.Scrollback < 0 || r.Scrollback > 5000 {
		r.Scrollback = 0
	}
	t, err := e.tmux()
	if err != nil {
		e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()})
		return
	}
	out, err := t.capture(ctx, c.AgentID, r.Scrollback)
	if err != nil {
		e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()})
		return
	}
	e.report(ctx, c.ID, Report{Status: "done", Result: out})
}

// capture is the terminal's screen, with scrollback lines above it, newest kept when long.
func (t tmux) capture(ctx context.Context, id int64, scrollback int) (string, error) {
	out, err := t.run(ctx, "capture-pane", "-p", "-J", "-t", "="+TmuxName(id)+":", "-S", strconv.Itoa(-scrollback))
	if len(out) > maxCapture { // keep the newest: the screen is at the end
		out = "…(earlier lines cut)\n" + out[len(out)-maxCapture:]
	}
	return out, err
}

// maxCapture stays under the hub's 256 KiB cap on a report's result.
const maxCapture = 200 << 10

// TermProviders are what a terminal can run.
var TermProviders = []string{"claude", "codex", "antigravity", "shell"}

func KnownTermProvider(p string) bool {
	for _, x := range TermProviders {
		if x == p {
			return true
		}
	}
	return false
}

func TermProviderName(p string) string {
	if p == "shell" {
		return "Shell"
	}
	return ProviderName(p)
}

// TermOpen is a term_open payload.
type TermOpen struct {
	ModelProvider string    `json:"-"`
	Provider      string    `json:"provider"`
	Cwd           string    `json:"cwd"` // absolute, or ~/...; '' = a scratch folder
	Model         string    `json:"model,omitempty"`
	Prompt        string    `json:"prompt,omitempty"` // the first message, typed into the CLI
	Worktree      *Worktree `json:"worktree,omitempty"`
	Ask           bool      `json:"ask,omitempty"`        // the CLI's normal approval prompts instead of every permission
	SessionID     string    `json:"session_id,omitempty"` // claude --session-id, so the hub knows its transcript
	Resume        string    `json:"resume,omitempty"`     // continue this conversation (claude --resume, codex resume); restarts only
	// Continue picks up the folder's latest conversation (agy -c): agy transcripts don't name their folder,
	// so the hub can't tell a restarted Antigravity terminal its conversation id.
	Continue bool   `json:"continue,omitempty"`
	Profile  string `json:"profile,omitempty"`
}

// TermAttach is a term_attach payload.
type TermAttach struct {
	Token string `json:"token"`
	Cols  int    `json:"cols"`
	Rows  int    `json:"rows"`
}

const tmuxSocket = "llm-brain"

func TmuxName(id int64) string { return "llmb-" + strconv.FormatInt(id, 10) }

// AttachCommand is how to reach the terminal from a shell on that Mac.
func AttachCommand(id int64) string { return "tmux -L " + tmuxSocket + " attach -t " + TmuxName(id) }

const tmuxConf = `# written by the llm-brain hub agent; used only by its own tmux server (-L llm-brain)
set -g history-limit 100000
set -g mouse on
set -g status off
set -g escape-time 10
set -g default-terminal "xterm-256color"
set -g set-clipboard on
set -g focus-events on
# Preserve Control+Enter and other modified keys through the terminal bridge.
set -s extended-keys on
set -s extended-keys-format csi-u
set -as terminal-features ",xterm*:extkeys"
set -g allow-passthrough on
setw -g aggressive-resize on
`

type tmux struct {
	bin, conf, sock string
}

// tmux finds tmux and writes its config under the state dir.
func (e *Executor) tmux() (tmux, error) {
	bin, err := lookPath("tmux", searchPath())
	if err != nil {
		return tmux{}, errors.New("tmux is not installed on this Mac (brew install tmux)")
	}
	conf := filepath.Join(e.StateDir, "tmux.conf")
	if b, err := os.ReadFile(conf); err != nil || string(b) != tmuxConf {
		if err := os.MkdirAll(e.StateDir, 0o755); err != nil {
			return tmux{}, err
		}
		if err := os.WriteFile(conf, []byte(tmuxConf), 0o644); err != nil {
			return tmux{}, err
		}
	}
	sock := e.TmuxSocket
	if sock == "" {
		sock = tmuxSocket
	}
	return tmux{bin: bin, conf: conf, sock: sock}, nil
}

// socketPath is where tmux -L puts the server's socket: $TMUX_TMPDIR (or /tmp)/tmux-<uid>/<name>.
func (t tmux) socketPath() string {
	dir := os.Getenv("TMUX_TMPDIR")
	if dir == "" {
		dir = "/tmp"
	}
	return filepath.Join(dir, fmt.Sprintf("tmux-%d", os.Getuid()), t.sock)
}

func (t tmux) cmd(args ...string) *exec.Cmd {
	c := exec.Command(t.bin, append([]string{"-L", t.sock, "-f", t.conf}, args...)...)
	c.Env = termEnv(nil)
	return c
}

func (t tmux) run(ctx context.Context, args ...string) (string, error) {
	return t.runIn(ctx, "", args...)
}

// runIn runs tmux with stdin as its input.
func (t tmux) runIn(ctx context.Context, stdin string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	c := exec.CommandContext(ctx, t.bin, append([]string{"-L", t.sock, "-f", t.conf}, args...)...)
	c.Env = termEnv(nil)
	c.Stdin = strings.NewReader(stdin)
	out, err := c.CombinedOutput()
	if err != nil {
		return string(out), fmt.Errorf("tmux %s: %v: %s", args[0], err, strings.TrimSpace(string(out)))
	}
	return string(out), nil
}

// termEnv is the environment for tmux and the shells it starts: ours, minus anything that would make a
// CLI think it runs inside another one, with a full PATH and a real TERM.
func termEnv(extra []string) []string {
	var env []string
	for _, kv := range os.Environ() {
		k, _, _ := strings.Cut(kv, "=")
		switch k {
		case "PATH", "TERM", "TMUX", "TMUX_PANE", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT", "ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN", "CPA_API_KEY",
			"CLAUDE_CONFIG_DIR", "CODEX_HOME", "GEMINI_CLI_HOME", "LLM_BRAIN_PROFILE": // a terminal gets its login from its profile only
			continue
		}
		env = append(env, kv)
	}
	env = append(env, "PATH="+searchPath(), "TERM=xterm-256color", "COLORTERM=truecolor")
	// launchd gives no locale; without a UTF-8 one tmux turns every non-ASCII byte (and a tab in -F
	// output) into '_', so the CLIs' glyphs and our own listing come out mangled.
	if os.Getenv("LC_ALL") == "" && os.Getenv("LC_CTYPE") == "" && !strings.Contains(strings.ToUpper(os.Getenv("LANG")), "UTF-8") {
		env = append(env, "LANG=en_US.UTF-8")
	}
	return append(env, extra...)
}

// Terminals lists this host's live terminals and the folder each started in; ok is false when the list
// can't be trusted (no tmux, or tmux failed), so the hub ends nothing on it.
func (e *Executor) Terminals(ctx context.Context) ([]store.TermSeen, bool) {
	t, err := e.tmux()
	if err != nil {
		return nil, false
	}
	out, err := t.run(ctx, "list-sessions", "-F", "#{session_name} #{session_path}")
	if err != nil {
		// Only a missing socket means "no terminals"; any other failure (a signal at shutdown, say) is unknown.
		if _, serr := os.Stat(t.socketPath()); errors.Is(serr, os.ErrNotExist) {
			return nil, true
		}
		return nil, false
	}
	var seen []store.TermSeen
	for _, l := range strings.Split(out, "\n") {
		name, cwd, _ := strings.Cut(strings.TrimSpace(l), " ") // our session names have no spaces
		if s, ok := strings.CutPrefix(name, "llmb-"); ok {
			if id, err := strconv.ParseInt(s, 10, 64); err == nil {
				seen = append(seen, store.TermSeen{ID: id, Cwd: cwd})
			}
		}
	}
	sort.Slice(seen, func(i, j int) bool { return seen[i].ID < seen[j].ID })
	return seen, true
}

// ErrTermEnded is the attach error that tells the hub the tmux session is gone.
const ErrTermEnded = "the terminal has ended"

// termLock serializes one terminal's open, kill and attach, so an End can't slip in before the Open it
// races and leave a session nobody manages.
func (e *Executor) termLock(id int64) *sync.Mutex {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.termMu == nil {
		e.termMu = map[int64]*sync.Mutex{}
	}
	m := e.termMu[id]
	if m == nil {
		m = &sync.Mutex{}
		e.termMu[id] = m
	}
	return m
}

// cancelOpen ends an open still in progress for the terminal (making its worktree, say), and marks the
// terminal killed so an open that hasn't started yet (same poll batch) never makes the session.
func (e *Executor) cancelOpen(id int64) {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.killed == nil {
		e.killed = map[int64]bool{}
	}
	e.killed[id] = true
	if c := e.opening[id]; c != nil {
		c()
	}
}

func (e *Executor) wasKilled(id int64) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.killed[id]
}

// TermScript is the shell command the tmux session runs: the CLI with every permission, then a login
// shell in the same folder when it exits, so the session stays a command line.
func TermScript(o TermOpen, gw Gateway, shell string) (string, []string, error) {
	if o.Model != "" && !modelRe.MatchString(o.Model) {
		return "", nil, fmt.Errorf("bad model name %q", o.Model)
	}
	if o.Resume != "" && !uuidRe.MatchString(o.Resume) {
		return "", nil, fmt.Errorf("bad session id %q", o.Resume)
	}
	var argv, env []string
	switch o.Provider {
	case "claude":
		argv = []string{"claude", "--dangerously-skip-permissions"}
		if o.Ask { // explicit, so a bypass default in the CLI's own settings doesn't win
			argv = []string{"claude", "--permission-mode", "manual"}
		}
		if o.Resume != "" {
			argv = append(argv, "--resume", o.Resume)
		} else if o.SessionID != "" {
			if !uuidRe.MatchString(o.SessionID) {
				return "", nil, fmt.Errorf("bad session id %q", o.SessionID)
			}
			argv = append(argv, "--session-id", o.SessionID)
		}
		if o.Model != "" {
			argv = append(argv, "--model", o.Model)
		}
		if gw.On() {
			env = []string{"ANTHROPIC_BASE_URL=" + gw.URL, "ANTHROPIC_AUTH_TOKEN=" + gw.Key}
		}
	case "codex":
		argv = []string{"codex", "--dangerously-bypass-approvals-and-sandbox"}
		if o.Ask {
			argv = []string{"codex", "--ask-for-approval", "on-request", "--sandbox", "workspace-write"}
		}
		if o.ModelProvider != "" {
			argv = append(argv, "-c", "model_provider="+strconv.Quote(o.ModelProvider))
		}
		if o.Model != "" {
			argv = append(argv, "-m", o.Model)
		}
		if gw.On() {
			argv = append(argv, "-c", "model_provider=cpa",
				"-c", fmt.Sprintf(`model_providers.cpa={name="CPA",base_url="%s/v1",env_key="CPA_API_KEY",wire_api="responses",requires_openai_auth=false}`,
					strings.TrimRight(gw.URL, "/")))
			env = []string{"CPA_API_KEY=" + gw.Key}
		}
		if o.Resume != "" { // codex resume [flags] <id>: the subcommand takes the same flags
			argv = append([]string{"codex", "resume"}, append(argv[1:], o.Resume)...)
		}
	case "antigravity":
		argv = []string{"agy", "--dangerously-skip-permissions"}
		if o.Ask { // edits auto-approved, commands asked
			argv = []string{"agy", "--mode", "accept-edits"}
		}
		if o.Resume != "" {
			argv = append(argv, "--conversation", o.Resume)
		} else if o.Continue {
			argv = append(argv, "--continue")
		}
		if o.Model != "" {
			argv = append(argv, "--model", o.Model)
		}
	case "shell":
		return "exec " + shellQuote(shell) + " -l", nil, nil
	default:
		return "", nil, fmt.Errorf("unknown CLI %q", o.Provider)
	}
	if p := strings.TrimSpace(o.Prompt); p != "" {
		if o.Provider == "antigravity" { // the = form keeps a prompt starting with '-' a value
			argv = append(argv, "--prompt-interactive="+p)
		} else {
			argv = append(argv, "--", p)
		}
	}
	q := make([]string, len(argv))
	for i, a := range argv {
		q[i] = shellQuote(a)
	}
	return strings.Join(q, " ") + "; exec " + shellQuote(shell) + " -l", env, nil
}

func userShell() string {
	if s := os.Getenv("SHELL"); s != "" && filepath.IsAbs(s) {
		return s
	}
	return "/bin/zsh"
}

// termCwd resolves the folder a terminal runs in. A terminal is a full shell, so any folder in the home
// directory will do; a worktree is still made the usual way, under the roots.
func (e *Executor) termCwd(ctx context.Context, id int64, o TermOpen) (string, error) {
	home, _ := os.UserHomeDir()
	if o.Cwd == "" {
		d := filepath.Join(e.StateDir, "terminals", strconv.FormatInt(id, 10))
		if err := os.MkdirAll(d, 0o755); err != nil {
			return "", err
		}
		return filepath.EvalSymlinks(d)
	}
	want := expandHome(o.Cwd)
	if filepath.Clean(want) == filepath.Clean(home) {
		return filepath.EvalSymlinks(home)
	}
	cwd, err := NewRoots([]string{home}).Validate(want)
	if err != nil {
		if errors.Is(err, ErrOutside) {
			return "", fmt.Errorf("%s is not in your home folder", o.Cwd)
		}
		return "", err
	}
	if o.Worktree != nil {
		return MakeWorktree(ctx, e.Roots, cwd, o.Worktree.Base, o.Worktree.Slug)
	}
	return cwd, nil
}

func (e *Executor) termOpen(ctx context.Context, c store.Command) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	e.mu.Lock()
	if e.opening == nil {
		e.opening = map[int64]context.CancelFunc{}
	}
	e.opening[c.AgentID] = cancel
	e.mu.Unlock()
	defer func() {
		e.mu.Lock()
		delete(e.opening, c.AgentID)
		e.mu.Unlock()
	}()
	l := e.termLock(c.AgentID)
	l.Lock()
	defer l.Unlock()
	var o TermOpen
	if err := json.Unmarshal(c.Payload, &o); err != nil {
		e.report(ctx, c.ID, Report{Status: "failed", Error: "bad payload: " + err.Error()})
		return
	}
	fail := func(err error) {
		e.logf("agent: terminal %d: %v", c.AgentID, err)
		e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()})
	}
	if !KnownTermProvider(o.Provider) {
		fail(fmt.Errorf("unknown CLI %q", o.Provider))
		return
	}
	penv, err := profileEnv(o.Profile)
	if err != nil {
		fail(err)
		return
	}
	customProvider, err := profileModelProvider(o)
	if err != nil {
		fail(err)
		return
	}
	o.ModelProvider = customProvider
	t, err := e.tmux()
	if err != nil {
		fail(err)
		return
	}
	cwd, err := e.termCwd(ctx, c.AgentID, o)
	if err == nil && (ctx.Err() != nil || e.wasKilled(c.AgentID)) {
		err = errors.New("ended before it started")
	}
	if err != nil {
		fail(err)
		return
	}
	gw := Gateway{}
	if customProvider == "" && e.Config.TerminalGateway && (o.Provider == "claude" || o.Provider == "codex") {
		gw = e.Config.ResolveGateway(ctx)
	}
	shell := userShell()
	script, env, err := TermScript(o, gw, shell)
	if err != nil {
		fail(err)
		return
	}

	env = append(env, penv...)
	args := []string{"new-session", "-d", "-s", TmuxName(c.AgentID), "-x", "200", "-y", "50", "-c", cwd}
	// LLM_BRAIN_REMOTE: nobody is at this Mac's screen, so a browser login must be approved elsewhere
	// (skills read it, e.g. aws-sso-login uses --use-device-code).
	env = append(env, "LLM_BRAIN_REMOTE=1", "LLM_BRAIN_TERMINAL="+strconv.FormatInt(c.AgentID, 10))
	for _, kv := range env {
		args = append(args, "-e", kv)
	}
	if o.Provider == "shell" {
		args = append(args, shell, "-l") // straight in: -lic + exec would run the startup files twice
	} else {
		// -i: an interactive login shell reads .zshrc too, so the CLI is on PATH however it was installed.
		args = append(args, shell, "-lic", script)
	}
	if ctx.Err() != nil || e.wasKilled(c.AgentID) { // an End came while it was getting ready
		fail(errors.New("ended before it started"))
		return
	}
	if _, err := t.run(context.WithoutCancel(ctx), args...); err != nil {
		fail(err)
		return
	}
	if o.Provider != "shell" {
		go e.acceptTrust(context.WithoutCancel(ctx), t, c.AgentID)
	}
	e.logf("agent: terminal %d: %s in %s (%s)", c.AgentID, o.Provider, cwd, TmuxName(c.AgentID))
	e.report(ctx, c.ID, Report{Status: "done", Cwd: cwd})
}

func (e *Executor) termKill(ctx context.Context, c store.Command) {
	e.cancelOpen(c.AgentID)
	l := e.termLock(c.AgentID)
	l.Lock()
	defer l.Unlock()
	t, err := e.tmux()
	if err != nil {
		e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()})
		return
	}
	if out, err := t.run(ctx, "kill-session", "-t", "="+TmuxName(c.AgentID)); err != nil && !strings.Contains(out, "can't find") {
		e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()})
		return
	}
	e.report(ctx, c.ID, Report{Status: "done"})
}

// termAttach bridges `tmux attach` to the hub. The command is done once the bridge is up; the bridge lives
// until either side closes, or this agent stops.
func (e *Executor) termAttach(ctx context.Context, c store.Command) {
	var a TermAttach
	if err := json.Unmarshal(c.Payload, &a); err != nil || a.Token == "" {
		e.report(ctx, c.ID, Report{Status: "failed", Error: "bad payload"})
		return
	}
	fail := func(err error) {
		e.logf("agent: terminal %d attach: %v", c.AgentID, err)
		e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()})
	}
	if e.HubURL == "" {
		fail(errors.New("this agent doesn't know the hub's address"))
		return
	}
	t, err := e.tmux()
	if err != nil {
		fail(err)
		return
	}
	name := TmuxName(c.AgentID)
	if _, err := t.run(ctx, "has-session", "-t", "="+name); err != nil {
		fail(errors.New(ErrTermEnded))
		return
	}
	u, err := url.Parse(strings.TrimRight(e.HubURL, "/") + "/api/agent/term/" + url.PathEscape(a.Token))
	if err != nil {
		fail(err)
		return
	}
	u.Scheme = map[string]string{"https": "wss"}[u.Scheme]
	if u.Scheme == "" {
		u.Scheme = "ws"
	}
	dctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	ws, _, err := websocket.Dial(dctx, u.String(), nil)
	cancel()
	if err != nil {
		fail(fmt.Errorf("dial hub: %w", err))
		return
	}
	ws.SetReadLimit(4 << 20)
	cmd := t.cmd("attach-session", "-t", "="+name)
	ptmx, err := pty.StartWithSize(cmd, &pty.Winsize{Cols: clampSize(a.Cols, 80), Rows: clampSize(a.Rows, 24)})
	if err != nil {
		ws.Close(websocket.StatusInternalError, "attach failed")
		fail(err)
		return
	}
	e.report(ctx, c.ID, Report{Status: "done"})
	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		// Ending the bridge kills the attach client (only the client: the tmux session keeps running) and
		// closes the pty, which also frees a write stuck on a full pty.
		bridge(ctx, ws, ptmx, func() {
			_ = cmd.Process.Kill()
			_ = ptmx.Close()
		})
		_ = cmd.Wait()
	}()
}

func clampSize(n, def int) uint16 {
	if n < 10 || n > 1000 {
		return uint16(def)
	}
	return uint16(n)
}

// bridge copies pty output to the websocket and websocket input to the pty until either side ends, then
// calls stop (once). Input goes through a queue to its own writer, so a pty that stops draining can't block
// the websocket reader; stop closing the pty unblocks that writer.
func bridge(ctx context.Context, ws *websocket.Conn, ptmx *os.File, stop func()) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	var once sync.Once
	done := func(code websocket.StatusCode, why string) {
		once.Do(func() {
			cancel()
			stop()
			_ = ws.Close(code, why)
		})
	}
	defer done(websocket.StatusGoingAway, "")
	go func() { // the agent stopping ends the bridge too
		<-ctx.Done()
		done(websocket.StatusGoingAway, "the agent stopped")
	}()
	in := make(chan []byte, 256)
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case b := <-in:
				if _, err := ptmx.Write(b); err != nil {
					done(websocket.StatusInternalError, "pty write failed")
					return
				}
			}
		}
	}()
	go func() {
		buf := make([]byte, 32<<10)
		for {
			n, err := ptmx.Read(buf)
			if n > 0 {
				wctx, wc := context.WithTimeout(ctx, 30*time.Second)
				werr := ws.Write(wctx, websocket.MessageBinary, buf[:n])
				wc()
				if werr != nil {
					done(websocket.StatusGoingAway, "")
					return
				}
			}
			if err != nil {
				reason := "detached"
				if !errors.Is(err, io.EOF) {
					reason = ErrTermEnded
				}
				done(websocket.StatusNormalClosure, reason)
				return
			}
		}
	}()
	for {
		typ, b, err := ws.Read(ctx)
		if err != nil {
			return
		}
		if typ == websocket.MessageBinary {
			select {
			case in <- b:
			case <-ctx.Done():
				return
			case <-time.After(10 * time.Second): // the pty hasn't taken input for 10 s
				done(websocket.StatusInternalError, "the terminal stopped reading input")
				return
			}
			continue
		}
		var m struct {
			T          string
			Cols, Rows int
		}
		if json.Unmarshal(b, &m) == nil && m.T == "resize" {
			_ = pty.Setsize(ptmx, &pty.Winsize{Cols: clampSize(m.Cols, 80), Rows: clampSize(m.Rows, 24)})
		}
	}
}

// homePlaces: the home folder and the folders directly in it, minus hidden ones and macOS's media/system
// folders, for the terminal folder picker.
func homePlaces() (string, []string) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", nil
	}
	skip := map[string]bool{"Library": true, "Applications": true, "Movies": true, "Music": true, "Pictures": true, "Public": true}
	ents, _ := os.ReadDir(home)
	var out []string
	for _, e := range ents {
		n := e.Name()
		if strings.HasPrefix(n, ".") || skip[n] || !e.IsDir() {
			continue
		}
		out = append(out, filepath.Join(home, n))
	}
	return home, out
}

// SessionTitle is a session_title payload: the transcript file (under ~/.claude/projects) and its session id.
type SessionTitle struct {
	Path  string `json:"path"`
	UUID  string `json:"uuid"`
	Title string `json:"title"`
}

// sessionTitle appends the line Claude's own /rename writes ({"type":"custom-title",...}) to a transcript,
// so `claude --resume`, the CLI and the hub all show the new name. One small O_APPEND write: safe next to a
// Claude process that is writing the same file.
func (e *Executor) sessionTitle(ctx context.Context, c store.Command) {
	var r SessionTitle
	if err := json.Unmarshal(c.Payload, &r); err != nil || r.Title == "" || !uuidRe.MatchString(r.UUID) {
		e.report(ctx, c.ID, Report{Status: "failed", Error: "bad payload"})
		return
	}
	fail := func(err error) { e.report(ctx, c.ID, Report{Status: "failed", Error: err.Error()}) }
	home, err := os.UserHomeDir()
	if err != nil {
		fail(err)
		return
	}
	real, err := filepath.EvalSymlinks(r.Path)
	inRoot := false
	for _, root := range transcriptRoots(home, ".claude/projects") {
		inRoot = inRoot || (err == nil && strings.HasPrefix(real, root+string(filepath.Separator)))
	}
	if err != nil || !inRoot || filepath.Ext(real) != ".jsonl" ||
		strings.TrimSuffix(filepath.Base(real), ".jsonl") != r.UUID {
		fail(errors.New("not this session's Claude transcript"))
		return
	}
	line, _ := json.Marshal(map[string]string{"type": "custom-title", "customTitle": r.Title, "sessionId": r.UUID})
	f, err := os.OpenFile(real, os.O_WRONLY|os.O_APPEND, 0)
	if err != nil {
		fail(err)
		return
	}
	defer f.Close()
	// Start on a new line if the file doesn't end with one.
	if st, err := f.Stat(); err == nil && st.Size() > 0 {
		b := make([]byte, 1)
		if rf, err := os.Open(real); err == nil {
			if _, err := rf.ReadAt(b, st.Size()-1); err == nil && b[0] != '\n' {
				line = append([]byte("\n"), line...)
			}
			rf.Close()
		}
	}
	if _, err := f.Write(append(line, '\n')); err != nil {
		fail(err)
		return
	}
	e.report(ctx, c.ID, Report{Status: "done"})
}
