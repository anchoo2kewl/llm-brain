package agent

import (
	"context"
	"encoding/json"
	"github.com/anchoo2kewl/llm-brain/hub/internal/store"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestProfilesDiscoverSeveralConfiguredServers(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	configs := map[string]string{
		"local": `model_provider = "local_ollama"
[model_providers.local_ollama]
name = "Local models"
base_url = "http://127.0.0.1:11434/v1?token=hidden-query#hidden-fragment"
[model_providers.local_ollama.auth]
command = "/must-not-run"
args = ["hidden-auth-command"]
`,
		"lab": `model_provider = "lab"
[model_providers.lab]
name = "Lab models"
base_url = "https://models.example.test/v1"
experimental_bearer_token = "hidden-bearer"
`,
	}
	for name, config := range configs {
		dir := filepath.Join(home, ".profiles", name, ".codex")
		if err := os.MkdirAll(dir, 0o700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(filepath.Join(dir, "config.toml"), []byte(config), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	profiles := Profiles()
	if len(profiles) != 3 || profiles[0].Name != "" || profiles[1].Name != "lab" || profiles[2].Name != "local" {
		t.Fatalf("unexpected profiles: %+v", profiles)
	}
	if profiles[1].Server == nil || profiles[1].Server.Name != "Lab models" || profiles[1].Server.Endpoint != "https://models.example.test" {
		t.Fatal("lab server metadata missing")
	}
	if profiles[2].Server == nil || profiles[2].Server.Endpoint != "http://127.0.0.1:11434" || profiles[2].Codex != "" {
		t.Fatal("local configuration was mistaken for an OAuth login")
	}
	raw, err := json.Marshal(profiles)
	if err != nil {
		t.Fatal(err)
	}
	for _, hidden := range []string{"hidden-query", "hidden-fragment", "hidden-auth-command", "hidden-bearer", "/must-not-run"} {
		if strings.Contains(string(raw), hidden) {
			t.Fatal("private configuration entered inventory")
		}
	}
	if !strings.Contains(profiles[2].Label(), "Local models (http://127.0.0.1:11434)") {
		t.Fatal("server missing from account label")
	}
}

func TestCodexServerRejectsCredentialURLsAndMalformedConfig(t *testing.T) {
	for _, config := range []string{
		`model_provider = "local"
[model_providers.local]
base_url = "https://api:secret@models.example.test/v1"`,
		`model_provider = "local"
[model_providers.local]
base_url = "file:///private/key"`,
		`model_provider = "local"
[model_providers.local]
base_url = "https://"`,
		`model_provider = "missing"`,
		`model_provider = [`,
		strings.Repeat("# filler\n", 30_000),
	} {
		dir := t.TempDir()
		if err := os.WriteFile(filepath.Join(dir, "config.toml"), []byte(config), 0o600); err != nil {
			t.Fatal(err)
		}
		if codexServer(dir) != nil {
			t.Fatal("unsafe or invalid server configuration accepted")
		}
	}
	if codexServer(t.TempDir()) != nil {
		t.Fatal("missing configuration created a server")
	}
}

func TestOnlyExplicitNamedCodexServerUsesNativeRoute(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".profiles", "local", ".codex")
	_ = os.MkdirAll(dir, 0o700)
	_ = os.WriteFile(filepath.Join(dir, "config.toml"), []byte("model_provider='local'\n[model_providers.local]\nbase_url='http://localhost:1234/v1'"), 0o600)
	custom, err := profileModelProvider(TermOpen{Provider: "codex", Profile: "local"})
	if err != nil || custom == "" {
		t.Fatal("explicit server route missing")
	}
	for _, o := range []TermOpen{{Provider: "claude", Profile: "local"}, {Provider: "codex"}, {Provider: "codex", Profile: "oauth"}} {
		custom, err := profileModelProvider(o)
		if err != nil || custom != "" {
			t.Fatal("ordinary profile route changed")
		}
	}
}

func TestRestartRejectsMissingProfileBeforeTmux(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	h := &recHub{}
	e := &Executor{Hub: h}
	payload, _ := json.Marshal(TermOpen{Provider: "codex", Profile: "missing"})
	e.termRestart(context.Background(), store.Command{ID: 1, Payload: payload})
	if len(h.reps) != 1 || !strings.Contains(h.reps[0].Error, "no profile") {
		t.Fatal("restart did not validate profile first")
	}
}

func TestNamedProfileTranscriptCannotUseDefaultResume(t *testing.T) {
	ctl := &Control{}
	_, err := ctl.Adopt(context.Background(), store.Session{Path: "/home/me/.profiles/local/.codex/sessions/test.jsonl"}, "", false)
	if err == nil || !strings.Contains(err.Error(), "named-profile") {
		t.Fatal("named transcript resumed under default login")
	}
}

func TestInvalidNamedProfileConfigFailsBeforeTerminalChanges(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".profiles", "private", ".codex")
	_ = os.MkdirAll(dir, 0o700)
	for _, cfg := range []string{strings.Repeat("# filler\n", 30000), "model_provider=[", "model_provider='local'\n[model_providers.local]\nbase_url='http://localhost:/v1'", "model_provider='local'\n[model_providers.local]\nbase_url='https://user:secret@example.test/v1'", "model_provider='local'\n[model_providers.local]\nbase_url='http://localhost/" + strings.Repeat("a", 4100) + "'", "model_provider='local'\n[model_providers.local]\nbase_url='http://localhost:65536/v1'", "model_provider='local'\n[model_providers.local]\nbase_url='https://'"} {
		_ = os.WriteFile(filepath.Join(dir, "config.toml"), []byte(cfg), 0o600)
		o := TermOpen{Provider: "codex", Profile: "private"}
		if _, err := profileModelProvider(o); err == nil {
			t.Fatal("invalid config selected a route")
		}
		for _, restart := range []bool{false, true} {
			h := &recHub{}
			e := &Executor{Hub: h}
			payload, _ := json.Marshal(o)
			c := store.Command{ID: 1, Payload: payload}
			if restart {
				e.termRestart(context.Background(), c)
			} else {
				e.termOpen(context.Background(), c)
			}
			if len(h.reps) != 1 || h.reps[0].Error != "cannot read profile configuration" {
				t.Fatal("config error was not checked before terminal changes")
			}
		}
	}
	config := filepath.Join(dir, "config.toml")
	_ = os.Remove(config)
	_ = os.Mkdir(config, 0o700)
	if _, err := profileModelProvider(TermOpen{Provider: "codex", Profile: "private"}); err == nil {
		t.Fatal("nonregular config accepted")
	}

}

func TestValidatedProviderStaysPinnedWhenConfigChanges(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".profiles", "local", ".codex")
	_ = os.MkdirAll(dir, 0o700)
	config := filepath.Join(dir, "config.toml")
	_ = os.WriteFile(config, []byte("model_provider='local'\n[model_providers.local]\nbase_url='http://localhost:1234/v1'"), 0o600)
	provider, err := profileModelProvider(TermOpen{Provider: "codex", Profile: "local"})
	if err != nil {
		t.Fatal(err)
	}
	_ = os.WriteFile(config, []byte("model_provider='openai'"), 0o600)
	script, _, err := TermScript(TermOpen{Provider: "codex", ModelProvider: provider}, Gateway{}, "/bin/sh")
	if err != nil || !strings.Contains(script, `model_provider="local"`) || strings.Contains(script, "http://") {
		t.Fatal("validated provider did not stay pinned")
	}
}

func TestEmptyProviderCannotAdvertiseAConfiguredServer(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".profiles", "local", ".codex")
	_ = os.MkdirAll(dir, 0o700)
	_ = os.WriteFile(filepath.Join(dir, "config.toml"), []byte(`[model_providers.""]
base_url="http://localhost:1234/v1"`), 0o600)
	if codexServer(dir) != nil {
		t.Fatal("implicit empty provider advertised")
	}
	provider, err := profileModelProvider(TermOpen{Provider: "codex", Profile: "local"})
	if err != nil || provider != "" {
		t.Fatal("implicit provider changed gateway route")
	}
}
func TestControlCharacterProviderIsRejected(t *testing.T) {
	dir := t.TempDir()
	_ = os.WriteFile(filepath.Join(dir, "config.toml"), []byte(`model_provider="bad\u0007"
[model_providers."bad\u0007"]
base_url="http://localhost:1234/v1"`), 0o600)
	if _, _, _, err := codexProvider(dir); err == nil {
		t.Fatal("control-character provider accepted")
	}
}

func TestBuiltinProviderTablesCannotClaimCustomRoutes(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	dir := filepath.Join(home, ".profiles", "local", ".codex")
	_ = os.MkdirAll(dir, 0o700)
	for _, id := range []string{"openai", "ollama", "lmstudio"} {
		config := "model_provider='" + id + "'\n[model_providers." + id + "]\nbase_url='http://localhost:1234/v1'"
		_ = os.WriteFile(filepath.Join(dir, "config.toml"), []byte(config), 0o600)
		if codexServer(dir) != nil {
			t.Fatal("built-in provider advertised custom route")
		}
		provider, err := profileModelProvider(TermOpen{Provider: "codex", Profile: "local"})
		if err != nil || provider != "" {
			t.Fatal("built-in provider bypassed ordinary routing")
		}
	}
}
