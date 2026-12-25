package store

import (
	"context"
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
)

func TestModelServerDisplayDoesNotExposeURLCredentials(t *testing.T) {
	for _, tc := range []struct{ input, want string }{
		{"http://localhost:1234/v1?api_key=hidden#hidden", "http://localhost:1234"},
		{"https://models.example.test/custom/private/path", "https://models.example.test"},
		{"http://[::1]:1234/v1", "http://[::1]:1234"},
		{"https://api:hidden@models.example.test/v1", ""},
		{"https://api@models.example.test/v1", ""},
		{"javascript:alert(1)", ""},
		{"//models.example.test/v1", ""},
		{"", ""},
		{"http://localhost:65536/v1", ""},
		{"http://localhost:0/v1", ""},
		{"http://localhost:/v1", "http://localhost"},
		{"http://[::1]:/v1", "http://[::1]"},
	} {
		result := NewModelServer("Models", tc.input)
		if tc.want == "" {
			if result != nil {
				t.Fatal("unsafe endpoint accepted")
			}
			continue
		}
		if result == nil || result.Endpoint != tc.want {
			t.Fatalf("origin mismatch for %q", tc.input)
		}
	}
	if NewModelServer("bad\nname", "http://localhost").Name != "Custom server" {
		t.Fatal("control characters reached server label")
	}
	p := Profile{Name: "work", Claude: "me@example.test", Codex: "coder@example.test"}
	if p.Label() != "work: Claude me@example.test · Codex coder@example.test" {
		t.Fatal("OAuth labels changed")
	}
	p.Server = NewModelServer("Models", "http://localhost:1234/v1")
	if !strings.Contains(p.Label(), "coder@example.test") || !strings.Contains(p.Label(), "Models (http://localhost:1234)") {
		t.Fatal("OAuth or server label missing")
	}
}

func TestProfileMetadataRoundTripSanitizesAgentInput(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "hub.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	ctx := context.Background()
	if err := s.SetAgentPlaces(ctx, "host", "/home/me", nil); err != nil {
		t.Fatal(err)
	}
	profiles := []Profile{{}, {Name: "local", Server: &ModelServer{Name: "Local", Endpoint: "http://localhost:1234/v1?token=hidden#hidden"}}, {Name: "unsafe", Server: &ModelServer{Name: "Unsafe", Endpoint: "https://api:hidden@example.test"}}}
	if err := s.SetAgentProfiles(ctx, "host", profiles); err != nil {
		t.Fatal(err)
	}
	got := s.AgentProfiles(ctx, "host")
	raw, err := json.Marshal(got)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 3 || got[1].Server == nil || got[1].Server.Endpoint != "http://localhost:1234" || got[2].Server != nil || strings.Contains(string(raw), "hidden") {
		t.Fatal("unsafe profile data persisted")
	}
}

func TestMalformedStoredProfileInventoryIsUnavailable(t *testing.T) {
	s, err := Open(filepath.Join(t.TempDir(), "hub.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	ctx := context.Background()
	if err := s.SetAgentPlaces(ctx, "host", "/home/me", nil); err != nil {
		t.Fatal(err)
	}
	if _, err := s.DB.ExecContext(ctx, `UPDATE agent_places SET profiles = ? WHERE host = ?`, `[{"name":12}]`, "host"); err != nil {
		t.Fatal(err)
	}
	if s.AgentProfiles(ctx, "host") != nil {
		t.Fatal("malformed stored profile inventory advertised")
	}
}
