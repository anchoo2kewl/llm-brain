package web

import (
	"context"
	"encoding/json"
	"net/http"
	"net/url"
	"strings"
	"testing"

	"github.com/anchoo2kewl/llm-brain/hub/internal/agent"
	"github.com/anchoo2kewl/llm-brain/hub/internal/store"
)

func TestConfiguredServersAreVisibleAndSelectable(t *testing.T) {
	r := newSessRig(t)
	ctx := context.Background()
	if err := r.st.SetAgentPlaces(ctx, "studio", "/Users/me", nil); err != nil {
		t.Fatal(err)
	}
	profiles := []store.Profile{{}, {Name: "local", Server: store.NewModelServer("Local", "http://localhost:1234/v1?key=hidden")}, {Name: "lab", Server: store.NewModelServer("Lab", "https://models.example.test/v1")}}
	if err := r.st.SetAgentProfiles(ctx, "studio", profiles); err != nil {
		t.Fatal(err)
	}
	status, raw, _ := r.get(t, "/api/profiles")
	if status != 200 || !strings.Contains(raw, "http://localhost:1234") || !strings.Contains(raw, "https://models.example.test") || strings.Contains(raw, "hidden") {
		t.Fatal("server inventory missing or unsafe")
	}
	status, page, _ := r.get(t, "/terminals/new?cli=codex")
	if status != 200 || !strings.Contains(page, `name="profile"`) || !strings.Contains(page, `value="local"`) || !strings.Contains(page, "Local (http://localhost:1234)") || !strings.Contains(page, "Lab (https://models.example.test)") {
		t.Fatal("account selector missing configured servers")
	}
	response, err := r.cl.PostForm(r.ts.URL+"/terminals/new", url.Values{"host": {"studio"}, "cli": {"codex"}, "profile": {"lab"}})
	if err != nil {
		t.Fatal(err)
	}
	response.Body.Close()
	if response.StatusCode != http.StatusSeeOther {
		t.Fatalf("profile open returned %d", response.StatusCode)
	}
	terminal, err := r.st.Terminal(ctx, 1)
	if err != nil || terminal.Profile != "lab" {
		t.Fatal("profile selection not stored")
	}
	commands, err := r.st.Commands(ctx, 1, 10)
	if err != nil || len(commands) != 1 {
		t.Fatal("open command missing")
	}
	var command agent.TermOpen
	if json.Unmarshal(commands[0].Payload, &command) != nil || command.Profile != "lab" {
		t.Fatal("profile selection not sent to host")
	}
	status, raw, _ = r.get(t, "/api/terminals")
	if status != 200 || !strings.Contains(raw, `"profile":"lab"`) {
		t.Fatal("selected server missing from terminal metadata")
	}
}

func TestProfileAPIUsesArrayBeforeFirstInventory(t *testing.T) {
	r := newSessRig(t)
	status, raw, _ := r.get(t, "/api/profiles")
	var profiles map[string][]store.Profile
	if status != 200 || json.Unmarshal([]byte(raw), &profiles) != nil {
		t.Fatal("profile inventory unavailable")
	}
	if list, ok := profiles["studio"]; !ok || list == nil || len(list) != 0 {
		t.Fatal("missing inventory was not an empty array")
	}
}
