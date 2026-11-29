package main

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const testKey = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
const host = "mac.local:8788"

// setup returns the gate in front of a hub that records what it gets.
func setup(t *testing.T) (http.Handler, *[]*http.Request, *bytes.Buffer) {
	t.Helper()
	var got []*http.Request
	hub := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		got = append(got, r.Clone(r.Context()))
		io.WriteString(w, "from the hub")
	}))
	t.Cleanup(hub.Close)
	u, err := url.Parse(hub.URL)
	if err != nil {
		t.Fatal(err)
	}
	logs := new(bytes.Buffer)
	return gate(testKey, []string{host}, u, log.New(logs, "", 0)), &got, logs
}

func request(method, target string) *http.Request {
	r := httptest.NewRequest(method, "https://"+host+target, nil)
	r.RemoteAddr = "192.168.1.50:50000"
	r.AddCookie(&http.Cookie{Name: cookie, Value: testKey})
	return r
}

func status(h http.Handler, r *http.Request) int {
	w := httptest.NewRecorder()
	h.ServeHTTP(w, r)
	return w.Code
}

func TestPhonePathsReachTheHub(t *testing.T) {
	h, got, _ := setup(t)
	for _, c := range [][2]string{
		{"GET", "/api/cluster/nodes"}, {"GET", "/api/terminals"}, {"GET", "/api/events"}, {"GET", "/healthz"},
		{"GET", "/api/hub-update/health"}, {"GET", "/terminals/12?view=term"}, {"GET", "/terminals/12/status"},
		{"GET", "/terminals/12/ws?cols=40&rows=20"}, {"GET", "/static/xterm/xterm.js"}, {"POST", "/terminals/new"},
		{"POST", "/terminals/12/rename"}, {"POST", "/api/terminals/12/send"},
	} {
		if code := status(h, request(c[0], c[1])); code != 200 {
			t.Errorf("%s %s: %d", c[0], c[1], code)
		}
	}
	if len(*got) != 12 {
		t.Fatalf("the hub got %d requests", len(*got))
	}
}

func TestOtherPathsAreRefused(t *testing.T) {
	h, got, _ := setup(t)
	for _, c := range [][2]string{
		{"GET", "/"}, {"GET", "/settings"}, {"GET", "/memory"}, {"GET", "/slack"}, {"GET", "/edit"}, {"GET", "/browse"},
		{"GET", "/api/search"}, {"GET", "/api/memory/status"}, {"POST", "/api/memory/key"},
		{"GET", "/api/agent/term/abc"}, {"POST", "/api/agent/file/abc"}, {"GET", "/api/agent/file/abc"},
		{"POST", "/api/ship/chunk"}, {"GET", "/api/ship/offsets"}, {"GET", "/api/cluster/memories"},
		{"GET", "/api/cluster/nodes/x"}, {"POST", "/hosts/mac/upload"}, {"GET", "/workspace"},
		{"POST", "/terminals/12/review"}, {"POST", "/terminals/12"}, {"DELETE", "/terminals/12"},
		{"GET", "/api/terminals/12"}, {"POST", "/api/terminals"}, {"GET", "/static/../api/agent/file/abc"},
		{"GET", "/static/%2e%2e/api/agent/file/abc"}, {"GET", "/static/%2E%2E%2Fsettings"},
		{"GET", "/static//x"}, {"GET", "//api/terminals"}, {"GET", "/api/terminals/"}, {"HEAD", "/api/terminals"},
	} {
		if code := status(h, request(c[0], c[1])); code != 403 {
			t.Errorf("%s %s: %d, want 403", c[0], c[1], code)
		}
	}
	if len(*got) != 0 {
		t.Fatalf("the hub got %s %s", (*got)[0].Method, (*got)[0].URL)
	}
}

func TestNoKeyNoHub(t *testing.T) {
	h, got, logs := setup(t)
	wrong := strings.Repeat("f", 64)
	for name, change := range map[string]func(*http.Request){
		"no cookie":    func(r *http.Request) { r.Header.Del("Cookie") },
		"wrong key":    func(r *http.Request) { r.Header.Set("Cookie", cookie+"="+wrong) },
		"short key":    func(r *http.Request) { r.Header.Set("Cookie", cookie+"="+testKey[:63]) },
		"other cookie": func(r *http.Request) { r.Header.Set("Cookie", "x="+testKey) },
		"bearer only": func(r *http.Request) {
			r.Header.Del("Cookie")
			r.Header.Set("Authorization", "Bearer "+testKey)
		},
	} {
		for _, target := range []string{"/api/terminals", "/static/ui.css", "/terminals/1/ws", "/settings"} {
			r := request("GET", target)
			change(r)
			if code := status(h, r); code != 401 {
				t.Errorf("%s %s: %d, want 401", name, target, code)
			}
		}
	}
	if len(*got) != 0 {
		t.Fatal("a request without the key reached the hub")
	}
	if strings.Contains(logs.String(), testKey[:20]) || strings.Contains(logs.String(), wrong) {
		t.Fatal("the log holds a key")
	}
}

func TestWhoMayAsk(t *testing.T) {
	h, got, _ := setup(t)
	for _, from := range []string{"203.0.113.5:1", "8.8.8.8:1", "100.100.1.1:1", "[2001:db8::1]:1", "junk"} {
		r := request("GET", "/api/terminals")
		r.RemoteAddr = from
		if code := status(h, r); code != 403 {
			t.Errorf("from %s: %d", from, code)
		}
	}
	for _, name := range []string{"evil.example:8788", "mac.local", "mac.local:9999", "127.0.0.1:8787"} {
		r := request("GET", "/api/terminals")
		r.Host = name
		if code := status(h, r); code != 403 {
			t.Errorf("host %s: %d", name, code)
		}
	}
	for origin, want := range map[string]int{
		"https://evil.example": 403, "http://" + host: 403, "null": 403, "https://" + host: 200, "https://MAC.local:8788": 200,
	} {
		r := request("POST", "/api/terminals/1/send")
		r.Header.Set("Origin", origin)
		if code := status(h, r); code != want {
			t.Errorf("origin %s: %d, want %d", origin, code, want)
		}
	}
	if len(*got) != 2 {
		t.Fatalf("the hub got %d requests, want 2", len(*got))
	}
}

func TestWhatTheHubGets(t *testing.T) {
	h, got, _ := setup(t)
	r := request("GET", "/terminals/3?view=term")
	r.AddCookie(&http.Cookie{Name: "view", Value: "term"})
	r.Header.Set("Tailscale-User-Login", "someone@example.com")
	r.Header.Set("X-Forwarded-For", "100.64.0.1")
	r.Header.Set("Origin", "https://"+host)
	if code := status(h, r); code != 200 {
		t.Fatal(code)
	}
	in := (*got)[0]
	if in.Host != host || in.Header.Get("Origin") != "https://"+host || in.URL.RawQuery != "view=term" {
		t.Errorf("host %q origin %q query %q", in.Host, in.Header.Get("Origin"), in.URL.RawQuery)
	}
	if in.Header.Get("Cookie") != "view=term" {
		t.Errorf("cookie %q", in.Header.Get("Cookie"))
	}
	if in.Header.Get("Tailscale-User-Login") != "" || in.Header.Get("X-Forwarded-For") != "" || in.Header.Get("X-Forwarded-Proto") != "https" {
		t.Errorf("headers %v", in.Header)
	}
}

// A real TLS connection: the certificate matches the pin, and an upgraded connection carries bytes both ways.
func TestSocketOverPinnedTLS(t *testing.T) {
	hub := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, rw, err := w.(http.Hijacker).Hijack()
		if err != nil {
			t.Error(err)
			return
		}
		defer c.Close()
		rw.WriteString("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n")
		rw.Flush()
		line, _ := rw.ReadString('\n')
		rw.WriteString("echo " + line)
		rw.Flush()
	}))
	defer hub.Close()
	u, err := url.Parse(hub.URL)
	if err != nil {
		t.Fatal(err)
	}
	s, err := load(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	front := httptest.NewUnstartedServer(gate(s.key, []string{host}, u, log.New(io.Discard, "", 0)))
	front.TLS = &tls.Config{Certificates: []tls.Certificate{s.certificate}, MinVersion: tls.VersionTLS13}
	front.StartTLS()
	defer front.Close()
	seen := ""
	c, err := tls.Dial("tcp", front.Listener.Addr().String(), &tls.Config{InsecureSkipVerify: true,
		VerifyPeerCertificate: func(raw [][]byte, _ [][]*x509.Certificate) error {
			sum := sha256.Sum256(raw[0])
			seen = hex.EncodeToString(sum[:])
			return nil
		}})
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	if seen != s.pin {
		t.Fatal("the certificate does not match the pin")
	}
	io.WriteString(c, "GET /terminals/1/ws HTTP/1.1\r\nHost: "+host+"\r\nCookie: "+cookie+"="+s.key+
		"\r\nOrigin: https://"+host+"\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n")
	in := bufio.NewReader(c)
	response, err := http.ReadResponse(in, nil)
	if err != nil || response.StatusCode != 101 {
		t.Fatal(response, err)
	}
	io.WriteString(c, "hello\n")
	if line, _ := in.ReadString('\n'); line != "echo hello\n" {
		t.Fatalf("got %q", line)
	}
}

func TestSecretsAndEntry(t *testing.T) {
	state := filepath.Join(t.TempDir(), "state")
	first, err := load(state)
	if err != nil {
		t.Fatal(err)
	}
	again, err := load(state)
	if err != nil || again.key != first.key || again.pin != first.pin {
		t.Fatal("the key or the certificate changed", err)
	}
	for file, mode := range map[string]os.FileMode{"": 0o700, "identity.pem": 0o600, "token": 0o600} {
		info, err := os.Stat(filepath.Join(state, file))
		if err != nil || info.Mode().Perm() != mode {
			t.Errorf("%q: %v %v", file, info.Mode().Perm(), err)
		}
	}

	out := filepath.Join(state, "entry")
	logs := new(bytes.Buffer)
	if err := run([]string{"entry", "-state", state, "-names", "My-Mac.local,192.168.1.2", "-out", out}, log.New(logs, "", 0)); err != nil {
		t.Fatal(err)
	}
	text, _ := os.ReadFile(out)
	suffix := "#bhpin=" + first.pin + "&bhkey=" + first.key
	if want := "https://my-mac.local:8788" + suffix + " https://192.168.1.2:8788" + suffix + "\n"; string(text) != want {
		t.Fatalf("entry %q", text)
	}
	if info, _ := os.Stat(out); info.Mode().Perm() != 0o600 || strings.Contains(logs.String(), first.key) {
		t.Fatal("the entry is not private")
	}

	os.WriteFile(filepath.Join(state, "token"), []byte("short\n"), 0o600)
	if _, err := load(state); err == nil {
		t.Fatal("a short key was accepted")
	}
}

func TestHubMustBeLocal(t *testing.T) {
	for _, bad := range []string{"http://192.168.1.2:8787", "http://example.com", "https://127.0.0.1:8787"} {
		err := run([]string{"serve", "-state", t.TempDir(), "-listen", "127.0.0.1", "-port", "0", "-hub", bad}, log.New(io.Discard, "", 0))
		if err == nil || !strings.Contains(err.Error(), "loopback") {
			t.Errorf("%s: %v", bad, err)
		}
	}
}

func TestHomeAddresses(t *testing.T) {
	found, err := homeAddresses()
	if err != nil {
		t.Fatal(err)
	}
	for _, a := range found {
		if ip := netip.MustParseAddr(a); !ip.IsPrivate() || net.ParseIP(a) == nil {
			t.Errorf("%s is not a private address", a)
		}
	}
	if got := hostValues([]string{"Mac.local", "10.0.0.2"}, 8788); strings.Join(got, " ") != "mac.local:8788 10.0.0.2:8788" {
		t.Errorf("hosts %v", got)
	}
}
