package web

import (
	"context"
	"io"
	"log"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/anchoo2kewl/llm-brain/hub/internal/ingest"
	"github.com/anchoo2kewl/llm-brain/hub/internal/search"
	"github.com/anchoo2kewl/llm-brain/hub/internal/store"
)

func TestAllowedPeer(t *testing.T) {
	for addr, want := range map[string]bool{
		"127.0.0.1:5000":        true,
		"[::1]:5000":            true,
		"100.64.1.2:1":          true,
		"100.127.255.255:1":     true,
		"100.128.0.1:1":         false,
		"192.168.1.10:1":        false,
		"[fd7a:115c:a1e0::1]:1": true,
		"8.8.8.8:53":            false,
		"garbage":               false,
	} {
		if got := AllowedPeer(addr); got != want {
			t.Errorf("%s: got %v want %v", addr, got, want)
		}
	}
}

func TestPagesEscapeTranscripts(t *testing.T) {
	st, err := store.Open(filepath.Join(t.TempDir(), "hub.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	eng := ingest.NewEngine(st, "acme", "acme/web-app")
	evil := `<script>alert(1)</script>`
	line := `{"type":"user","sessionId":"s","timestamp":"2026-10-14T20:00:00Z","cwd":"/w","message":{"role":"user","content":"` + strings.ReplaceAll(evil, `"`, `\"`) + `"}}` + "\n"
	if _, err := eng.Chunk(context.Background(), ingest.Chunk{Host: "h", Kind: ingest.KindClaude, Path: "/p/x/s.jsonl", Mtime: time.Now(), Data: []byte(line)}); err != nil {
		t.Fatal(err)
	}
	srv, err := New(st, eng, t.TempDir(), "h", log.New(io.Discard, "", 0))
	if err != nil {
		t.Fatal(err)
	}
	ts := httptest.NewServer(srv.Handler())
	defer ts.Close()
	for _, p := range []string{"/", "/fleet", "/inbox", "/now", "/settings", "/offline", "/manifest.webmanifest", "/sw.js", "/sessions", "/sessions/1", "/search?q=alert", "/runs", "/hosts", "/sessions/1/more?after=0"} {
		resp, err := http.Get(ts.URL + p)
		if err != nil {
			t.Fatal(err)
		}
		body, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != 200 {
			t.Fatalf("%s: %d %s", p, resp.StatusCode, body)
		}
		if strings.Contains(string(body), evil) {
			t.Fatalf("%s: unescaped transcript text", p)
		}
		if p != "/" && p != "/fleet" && p != "/inbox" && p != "/now" && p != "/settings" && p != "/offline" && p != "/manifest.webmanifest" && p != "/sw.js" && p != "/runs" && p != "/hosts" && !strings.Contains(string(body), "&lt;script&gt;") {
			t.Fatalf("%s: transcript text missing", p)
		}
	}
}

func TestOverviewInspectionData(t *testing.T) {
	st, err := store.Open(filepath.Join(t.TempDir(), "hub.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	eng := ingest.NewEngine(st, "acme", "acme/web-app")
	state := t.TempDir()
	snapshot := `{"host":"studio","at":"2026-10-14T20:00:00Z","max_in_flight":2,"owned":[{"number":1}],"roles":{"implementer":"claude","internal_reviewer":"codex","pr_reviewer":"claude"}}`
	if err := os.WriteFile(filepath.Join(state, "status.json"), []byte(snapshot), 0600); err != nil {
		t.Fatal(err)
	}
	quota := `{"timestamp":"2026-10-14T20:00:00Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":42,"window_minutes":300,"resets_at":4102444800}}}}` + "\n"
	if _, err := eng.Chunk(context.Background(), ingest.Chunk{Host: "studio", Kind: ingest.KindCodex, Path: "/s/test.jsonl", Mtime: time.Now(), Data: []byte(quota)}); err != nil {
		t.Fatal(err)
	}
	if _, err := st.DB.Exec(`INSERT INTO sessions (host,path,provider,model,message_count) VALUES ('studio','/test','claude','<script>bad</script>',3)`); err != nil {
		t.Fatal(err)
	}
	srv, err := New(st, eng, state, "studio", log.New(io.Discard, "", 0))
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{"/fleet", "/fleet?fragment=1"} {
		w := httptest.NewRecorder()
		srv.Handler().ServeHTTP(w, httptest.NewRequest("GET", path, nil))
		body := w.Body.String()
		if w.Code != 200 {
			t.Fatalf("%d: %s", w.Code, body)
		}
		for _, want := range []string{"of 2 issue slots available", "58% left", "Routing", "LLMs &amp; models", "Accounts (gateway)", "Gateway not reachable", "&lt;script&gt;bad&lt;/script&gt;"} {
			if !strings.Contains(body, want) {
				t.Errorf("%s missing %q", path, want)
			}
		}
		if strings.Contains(body, "<script>bad</script>") {
			t.Fatal("unescaped model")
		}
	}
}

func TestSearchPageUsesIndex(t *testing.T) {
	st, err := store.Open(filepath.Join(t.TempDir(), "hub.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	idx, err := search.Open("", st, log.New(io.Discard, "", 0))
	if err != nil {
		t.Fatal(err)
	}
	defer idx.Close()
	eng := ingest.NewEngine(st, "acme", "acme/web-app")
	srv, err := New(st, eng, t.TempDir(), "h", log.New(io.Discard, "", 0))
	if err != nil {
		t.Fatal(err)
	}
	srv.Index = idx
	ts := httptest.NewServer(srv.Handler())
	defer ts.Close()
	get := func(p string) string {
		resp, err := http.Get(ts.URL + p)
		if err != nil {
			t.Fatal(err)
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		if resp.StatusCode != 200 {
			t.Fatalf("%s: %d %s", p, resp.StatusCode, b)
		}
		return string(b)
	}
	// Before the first build finishes, search scans the store and says so.
	line := `{"type":"user","sessionId":"s","timestamp":"2026-10-14T20:00:00Z","cwd":"/w","message":{"role":"user","content":"ship <b>app2#835</b> today"}}` + "\n"
	if _, err := eng.Chunk(context.Background(), ingest.Chunk{Host: "h", Kind: ingest.KindClaude, Path: "/p/x/s.jsonl", Mtime: time.Now(), Data: []byte(line)}); err != nil {
		t.Fatal(err)
	}
	if b := get("/search?q=app2%23835"); !strings.Contains(b, "building index") || !strings.Contains(b, "<mark>app2#835</mark>") {
		t.Fatalf("fallback page: %s", b)
	}
	if err := idx.Sync(context.Background()); err != nil || !idx.Ready() {
		t.Fatalf("build: %v", err)
	}
	b := get("/search?q=app2%23835")
	if strings.Contains(b, "building index") || !strings.Contains(b, "<mark>app2#835</mark>") || strings.Contains(b, "<b>app2") ||
		!strings.Contains(b, `href="/sessions/1?after=0#m1"`) {
		t.Fatalf("indexed page: %s", b)
	}
	if b := get("/search?type=session"); !strings.Contains(b, "/sessions/1") {
		t.Fatalf("type menu: %s", b)
	}
}

func TestStandaloneNodes(t *testing.T) {
	srv, err := New(nil, nil, t.TempDir(), "mini", log.Default())
	if err != nil {
		t.Fatal(err)
	}
	handler := srv.Handler()
	req := httptest.NewRequest("GET", "/api/cluster/nodes", nil)
	w := httptest.NewRecorder()
	handler.ServeHTTP(w, req)
	if w.Code != http.StatusForbidden {
		t.Fatalf("external request got %d", w.Code)
	}
	req.RemoteAddr = "100.64.1.2:1234"
	w = httptest.NewRecorder()
	handler.ServeHTTP(w, req)
	if w.Code != 200 || strings.TrimSpace(w.Body.String()) != `{"peers":[],"self":{"node":"mini"}}` {
		t.Fatalf("discovery got %d %s", w.Code, w.Body)
	}
}
