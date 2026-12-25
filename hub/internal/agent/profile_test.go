package agent

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/anchoo2kewl/llm-brain/hub/internal/store"
)

func TestProfiles(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	write := func(p, s string) {
		must(os.MkdirAll(filepath.Dir(p), 0o700))
		must(os.WriteFile(p, []byte(s), 0o600))
	}
	write(filepath.Join(home, ".claude.json"), `{"oauthAccount":{"emailAddress":"me@home.test"}}`)
	write(filepath.Join(home, ".claude", "skills", "x"), "")
	claims := base64.RawURLEncoding.EncodeToString([]byte(`{"email":"me@work.test"}`))
	write(filepath.Join(home, ".profiles", "work", ".codex", "auth.json"), `{"tokens":{"id_token":"h.`+claims+`.s"}}`)
	must(os.MkdirAll(filepath.Join(home, ".profiles", "Bad Name"), 0o700))

	ps := Profiles()
	if len(ps) != 2 || ps[0].Name != "" || ps[0].Claude != "me@home.test" || ps[1].Name != "work" || ps[1].Codex != "me@work.test" || ps[1].Claude != "" {
		t.Fatalf("profiles = %+v", ps)
	}
	if env, err := profileEnv(""); err != nil || env != nil {
		t.Fatalf("default profile: %v %v", env, err)
	}
	for _, bad := range []string{"nope", "../work", "Bad Name"} {
		if _, err := profileEnv(bad); err == nil {
			t.Errorf("profileEnv(%q) must fail", bad)
		}
	}
	env, err := profileEnv("work")
	must(err)
	root := filepath.Join(home, ".profiles", "work")
	if got := strings.Join(env, " "); !strings.Contains(got, "CLAUDE_CONFIG_DIR="+root+"/.claude") || !strings.Contains(got, "CODEX_HOME="+root+"/.codex") {
		t.Fatalf("env = %v", env)
	}
	if dst, err := os.Readlink(filepath.Join(root, ".claude", "skills")); err != nil || dst != filepath.Join(home, ".claude", "skills") {
		t.Fatalf("skills link = %q %v", dst, err)
	}
	// A terminal never inherits a login from the hub's own environment.
	t.Setenv("CLAUDE_CONFIG_DIR", "/elsewhere")
	t.Setenv("LLM_BRAIN_PROFILE", "wrong")
	t.Setenv("ANTHROPIC_BASE_URL", "http://old")
	for _, kv := range termEnv(nil) {
		if strings.HasPrefix(kv, "CLAUDE_CONFIG_DIR=") || strings.HasPrefix(kv, "ANTHROPIC_BASE_URL=") || strings.HasPrefix(kv, "LLM_BRAIN_PROFILE=") {
			t.Errorf("termEnv kept %s", kv)
		}
	}
}

func TestSelectedProfileSurvivesTerminalRestart(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	if err := r.hub.Inventory(ctx, Inventory{Host: "studio", Home: "/Users/me", Profiles: []store.Profile{{}, {Name: "local", Server: store.NewModelServer("Local", "http://localhost:1234/v1")}}}); err != nil {
		t.Fatal(err)
	}
	if _, err := r.ctl.OpenTerminal(ctx, TermReq{Host: "studio", Provider: "codex", Profile: "missing"}); err == nil {
		t.Fatal("unknown profile accepted")
	}
	id, err := r.ctl.OpenTerminal(ctx, TermReq{Host: "studio", Provider: "codex", Profile: "local"})
	if err != nil {
		t.Fatal(err)
	}
	commands, err := r.st.Commands(ctx, id, 10)
	if err != nil || len(commands) == 0 {
		t.Fatal("open command missing")
	}
	var open TermOpen
	if err := json.Unmarshal(commands[0].Payload, &open); err != nil {
		t.Fatal(err)
	}
	if open.Profile != "local" {
		t.Fatal("selected profile not delivered to host")
	}
	if err := r.st.ApplyTermReport(ctx, commands[0].ID, "done", "{}", id, "live", "/Users/me/app", ""); err != nil {
		t.Fatal(err)
	}
	cid, err := r.ctl.RestartTerminal(ctx, id, "")
	if err != nil {
		t.Fatal(err)
	}
	command, err := r.st.Command(ctx, cid)
	if err != nil {
		t.Fatal(err)
	}
	var restart TermOpen
	if json.Unmarshal(command.Payload, &restart) != nil || restart.Profile != "local" {
		t.Fatal("restart lost profile")
	}
	terminal, err := r.st.Terminal(ctx, id)
	if err != nil || terminal.Profile != "local" {
		t.Fatal("stored terminal lost profile")
	}
}

func TestProfileConfigurationCannotBeServedAsAFile(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".profiles", "local", ".codex")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	config := filepath.Join(dir, "config.toml")
	if err := os.WriteFile(config, []byte("model_provider = 'local'"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := HomePath(config); err == nil {
		t.Fatal("profile configuration was served")
	}
	if err := os.Symlink(dir, filepath.Join(home, "visible")); err != nil {
		t.Fatal(err)
	}
	if _, err := HomePath(filepath.Join(home, "visible", "config.toml")); err == nil {
		t.Fatal("symlink exposed profile configuration")
	}
}

func TestMissingProfileDoesNotCreateScratchFolder(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	state := t.TempDir()
	h := &recHub{}
	e := &Executor{Hub: h, StateDir: state}
	b, _ := json.Marshal(TermOpen{Provider: "codex", Profile: "missing"})
	e.termOpen(context.Background(), store.Command{ID: 1, AgentID: 1, Payload: b})
	if len(h.reps) != 1 || !strings.Contains(h.reps[0].Error, "no profile") {
		t.Fatal("missing profile was not checked first")
	}
	entries, err := os.ReadDir(state)
	if err != nil || len(entries) != 0 {
		t.Fatal("failed profile created terminal state")
	}
}

func TestMalformedLoginsAreNotAdvertised(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "claude.json")
	_ = os.WriteFile(path, []byte(`{"oauthAccount":{"emailAddress":42}}`), 0o600)
	if claudeLogin(path) != "" {
		t.Fatal("invalid Claude login advertised")
	}
	claims := base64.RawURLEncoding.EncodeToString([]byte(`{"email":42}`))
	raw, _ := json.Marshal(map[string]any{"tokens": map[string]string{"id_token": "x." + claims + ".x"}})
	_ = os.WriteFile(filepath.Join(dir, "auth.json"), raw, 0o600)
	if codexLogin(dir) != "" {
		t.Fatal("invalid Codex login advertised")
	}
}
