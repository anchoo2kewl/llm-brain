// Package web is the hub's UI and ship API. Pages are server-rendered with html/template (every transcript
// byte is escaped by the template engine); a little vanilla JS polls for live updates.
package web

import (
	"context"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"html/template"
	"io/fs"
	"log"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/anchoo2kewl/llm-brain/hub/internal/chat"
	"github.com/anchoo2kewl/llm-brain/hub/internal/ingest"
	"github.com/anchoo2kewl/llm-brain/hub/internal/insights"
	"github.com/anchoo2kewl/llm-brain/hub/internal/memory"
	"github.com/anchoo2kewl/llm-brain/hub/internal/search"
	"github.com/anchoo2kewl/llm-brain/hub/internal/store"
)

//go:embed templates/*.html
var templateFS embed.FS

//go:embed static
var staticFS embed.FS

type Server struct {
	HubUpdateVersion string
	HubUpdateCommand string

	ReviewHTTP *http.Client // optional transport for the existing Telegram connector

	Store    *store.Store
	Engine   *ingest.Engine
	StateDir string // where status.json lives
	Host     string
	Log      *log.Logger
	Index    *search.Index // nil: search scans the store
	Chat     *chat.Poller  // nil: the Slack settings page can't connect or list channels
	Insights *insights.Cache
	Agents   *Sessions       // nil: no session control or chats (sessions.go)
	Events   *Events         // the live stream every page listens to (events.go)
	Push     *Push           // nil: no push notifications (push.go)
	Memory   *memory.Service // nil: no shared agent memory (memory.go)

	pages map[string]*template.Template
}

func New(s *store.Store, e *ingest.Engine, stateDir, host string, lg *log.Logger) (*Server, error) {
	srv := &Server{Store: s, Engine: e, StateDir: stateDir, Host: host, Log: lg, Events: newEvents(), pages: map[string]*template.Template{}}
	names, err := fs.Glob(templateFS, "templates/*.html")
	if err != nil {
		return nil, err
	}
	fm := template.FuncMap{}
	for k, v := range funcs {
		fm[k] = v
	}
	fm["canClose"] = func() bool { return srv.Agents != nil } // session control is on: Close works
	for _, n := range names {
		base := filepath.Base(n)
		if base == "layout.html" || base == "parts.html" {
			continue
		}
		t, err := template.New("").Funcs(fm).ParseFS(templateFS, "templates/layout.html", "templates/parts.html", n)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", n, err)
		}
		srv.pages[strings.TrimSuffix(base, ".html")] = t
	}
	return srv, nil
}

func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	s.hubUpdateRoutes(mux)
	static, _ := fs.Sub(staticFS, "static")
	mux.Handle("GET /static/", http.StripPrefix("/static/", http.FileServerFS(static)))
	mux.HandleFunc("GET /{$}", s.home)
	mux.HandleFunc("GET /fleet", s.overview)
	mux.HandleFunc("GET /now", s.nowPage)
	mux.HandleFunc("GET /api/events", s.tailnetOnly(s.eventsSSE))
	s.inboxRoutes(mux)
	s.pushRoutes(mux)
	s.appRoutes(mux)
	mux.HandleFunc("GET /status.json", s.statusJSON)
	mux.HandleFunc("GET /runs", s.runs)
	mux.HandleFunc("GET /runs/{id}", s.run)
	mux.HandleFunc("GET /runs/{id}/log", s.runLog)
	mux.HandleFunc("GET /log/{name}", s.logByName) // the old dashboard's log links
	mux.HandleFunc("GET /sessions", s.sessions)
	mux.HandleFunc("GET /sessions/{id}", s.session)
	mux.HandleFunc("GET /sessions/{id}/more", s.sessionMore)
	mux.HandleFunc("GET /messages/{id}/raw", s.messageRaw)
	mux.HandleFunc("GET /search", s.search)
	mux.HandleFunc("GET /hosts", s.hosts)
	mux.HandleFunc("GET /chat", s.chatPage)
	mux.HandleFunc("GET /slack", s.chatPage)
	mux.HandleFunc("GET /settings/slack", s.slackSettings)
	mux.HandleFunc("POST /settings/slack", s.tailnetOnly(s.slackSave))
	mux.HandleFunc("POST /settings/slack/token", s.tailnetOnly(s.slackToken))
	mux.HandleFunc("GET /api/chat/messages", s.tailnetOnly(s.chatMessagesAPI))
	mux.HandleFunc("GET /api/chat/me", s.tailnetOnly(s.chatMeAPI))
	mux.HandleFunc("GET /favicon.ico", func(w http.ResponseWriter, r *http.Request) {
		http.Redirect(w, r, "/static/logo.svg", http.StatusMovedPermanently)
	})
	s.registerInsights(mux)
	// Standalone builds have one node and no remote peers.
	mux.HandleFunc("GET /api/cluster/nodes", s.tailnetOnly(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{
			"self":  map[string]string{"node": s.Host},
			"peers": []any{},
		})
	}))
	s.sessionRoutes(mux)
	s.memoryRoutes(mux)
	mux.HandleFunc("POST /api/reviews/alert", s.tailnetOnly(s.sameSite(s.reviewAlert)))
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write([]byte("ok\n")) })
	mux.HandleFunc("GET /api/ship/offsets", s.tailnetOnly(s.shipOffsets))
	mux.HandleFunc("POST /api/ship/chunk", s.tailnetOnly(s.shipChunk))
	mux.HandleFunc("POST /api/ship/heartbeat", s.tailnetOnly(s.shipHeartbeat))
	return securityHeaders(mux)
}

func securityHeaders(h http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		w.Header().Set("Content-Security-Policy", "default-src 'self'; style-src 'self'; script-src 'self'; img-src 'self' data:")
		h.ServeHTTP(w, r)
	})
}

// ---------------------------------------------------------------- tailnet guard

var cgnat = netip.MustParsePrefix("100.64.0.0/10")

// AllowedPeer: loopback or a Tailscale address (100.64.0.0/10, or Tailscale's fd7a:115c:a1e0::/48).
func AllowedPeer(remote string) bool {
	host, _, err := net.SplitHostPort(remote)
	if err != nil {
		host = remote
	}
	a, err := netip.ParseAddr(host)
	if err != nil {
		return false
	}
	a = a.Unmap()
	return a.IsLoopback() || cgnat.Contains(a) || netip.MustParsePrefix("fd7a:115c:a1e0::/48").Contains(a)
}

func (s *Server) tailnetOnly(h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if !AllowedPeer(r.RemoteAddr) {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		h(w, r)
	}
}

// ---------------------------------------------------------------- ship API

func (s *Server) shipOffsets(w http.ResponseWriter, r *http.Request) {
	m, err := s.Engine.Offsets(r.Context(), r.URL.Query().Get("host"))
	if err != nil {
		s.fail(w, err)
		return
	}
	writeJSON(w, http.StatusOK, m)
}

func (s *Server) shipChunk(w http.ResponseWriter, r *http.Request) {
	c, err := ingest.DecodeChunk(r, ingest.MaxLine+1<<20)
	if err != nil {
		writeJSON(w, http.StatusBadRequest, ingest.OffsetReply{Error: err.Error()})
		return
	}
	off, err := s.Engine.Chunk(r.Context(), c)
	switch {
	case errors.Is(err, ingest.ErrOffset):
		writeJSON(w, http.StatusConflict, ingest.OffsetReply{Offset: off, Error: "offset mismatch"})
	case err != nil:
		s.Log.Printf("ship chunk %s %s: %v", c.Host, c.Path, err)
		writeJSON(w, http.StatusInternalServerError, ingest.OffsetReply{Error: err.Error()})
	default:
		writeJSON(w, http.StatusOK, ingest.OffsetReply{Offset: off})
	}
}

func (s *Server) shipHeartbeat(w http.ResponseWriter, r *http.Request) {
	var hb ingest.Heartbeat
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<20)).Decode(&hb); err != nil {
		http.Error(w, err.Error(), http.StatusBadRequest)
		return
	}
	if err := s.Engine.Heartbeat(r.Context(), hb); err != nil {
		s.fail(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]bool{"ok": true})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

// ---------------------------------------------------------------- pages

func (s *Server) render(w http.ResponseWriter, page, tmpl string, data any) {
	t, ok := s.pages[page]
	if !ok {
		http.Error(w, "no template "+page, http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	if err := t.ExecuteTemplate(w, tmpl, data); err != nil {
		s.Log.Printf("render %s: %v", page, err)
	}
}

func (s *Server) fail(w http.ResponseWriter, err error) {
	if errors.Is(err, store.ErrNotFound) {
		http.Error(w, "not found", http.StatusNotFound)
		return
	}
	s.Log.Printf("error: %v", err)
	http.Error(w, "internal error", http.StatusInternalServerError)
}

type page struct {
	Title string
	Nav   string
	Q     string
	Embed bool // shown inside another page (the workspace): no header
}

func pathID(r *http.Request) (int64, bool) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	return id, err == nil && id > 0
}

// overview: everything the old dashboard showed (from status.json) plus agents running on every host.
func (s *Server) overview(w http.ResponseWriter, r *http.Request) {
	ctx := r.Context()
	data := struct {
		page
		Status     *Status
		StatusErr  string
		Runs       []store.Run
		Live       []store.Session
		Events     []store.Event
		Hosts      []store.Host
		RecentRuns []store.Run
		Models     []store.ModelUsage
		Quotas     []store.QuotaObservation
		Gateway    []store.GatewayAccount
		GwRequests []store.GatewayRequest
		Chat       store.ChatCounts
		ChatOn     bool
		Now        time.Time
		Insight    *insights.Report // last 24h, for KPI tiles, gauges and sparklines (nil if it can't be built)
	}{page: page{Title: "Fleet", Nav: "overview"}, Now: time.Now()}
	data.Insight, _ = s.Insights.Get(ctx, insights.Ranges[0])
	st, err := readStatus(filepath.Join(s.StateDir, "status.json"))
	if err != nil {
		data.StatusErr = err.Error()
	}
	data.Status = st
	var errs []error
	var e error
	data.Runs, e = s.Store.RunningRuns(ctx)
	errs = append(errs, e)
	data.Live, e = s.Store.LiveSessions(ctx)
	errs = append(errs, e)
	data.Events, e = s.Store.Events(ctx, 40)
	errs = append(errs, e)
	data.Hosts, e = s.Store.Hosts(ctx)
	errs = append(errs, e)
	data.Quotas, e = s.Store.Quotas(ctx)
	errs = append(errs, e)
	data.Gateway, e = s.Store.GatewayAccounts(ctx)
	errs = append(errs, e)
	data.GwRequests, e = s.Store.RecentGatewayRequests(ctx, 12)
	errs = append(errs, e)
	data.Models, e = s.Store.ModelUsage(ctx)
	errs = append(errs, e)
	data.RecentRuns, e = s.Store.Runs(ctx, store.RunFilter{Limit: 10})
	errs = append(errs, e)
	data.Chat, e = s.Store.ChatCounts(ctx, time.Now().Add(-24*time.Hour))
	errs = append(errs, e)
	if tok, _ := s.Store.Setting(ctx, store.KeySlackToken); tok != "" || data.Chat.Total > 0 {
		data.ChatOn = true
	}
	if err := errors.Join(errs...); err != nil {
		s.fail(w, err)
		return
	}
	// A running fleet worker's own transcript is shown on its run row, not again as a session.
	linked := map[int64]bool{}
	for _, r := range data.Runs {
		linked[r.SessionID] = true
	}
	live := data.Live[:0]
	for _, x := range data.Live {
		if !linked[x.ID] {
			live = append(live, x)
		}
	}
	data.Live = live
	tmpl := "layout"
	if r.URL.Query().Get("fragment") == "1" {
		tmpl = "content"
	}
	s.render(w, "overview", tmpl, data)
}

func (s *Server) statusJSON(w http.ResponseWriter, r *http.Request) {
	b, err := os.ReadFile(filepath.Join(s.StateDir, "status.json"))
	if err != nil {
		b = []byte("{}")
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(b)
}

func (s *Server) runs(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	f := store.RunFilter{Kind: q.Get("kind"), Status: q.Get("status"), Host: q.Get("host"), Provider: q.Get("provider"), Q: strings.TrimSpace(q.Get("q"))}
	runs, err := s.Store.Runs(r.Context(), f)
	if err != nil {
		s.fail(w, err)
		return
	}
	opts := map[string][]string{}
	for _, c := range []string{"kind", "status", "host", "provider"} {
		opts[c], _ = s.Store.Distinct(r.Context(), "runs", c)
	}
	s.render(w, "runs", "layout", struct {
		page
		F    store.RunFilter
		Runs []store.Run
		Opts map[string][]string
	}{page{Title: "Runs", Nav: "runs", Q: f.Q}, f, runs, opts})
}

func (s *Server) run(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(r)
	if !ok {
		http.NotFound(w, r)
		return
	}
	run, err := s.Store.Run(r.Context(), id)
	if err != nil {
		s.fail(w, err)
		return
	}
	var sess *store.Session
	if run.SessionID > 0 {
		if x, err := s.Store.Session(r.Context(), run.SessionID); err == nil {
			sess = &x
		}
	}
	s.render(w, "run", "layout", struct {
		page
		Run     store.Run
		Session *store.Session
		Stats   *insights.SessionStats
	}{page{Title: run.Key, Nav: "runs"}, run, sess, s.sessionStats(r, run.SessionID)})
}

// runLog serves the log from a byte offset, for live tailing.
func (s *Server) runLog(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(r)
	if !ok {
		http.NotFound(w, r)
		return
	}
	logText, status, ended, err := s.Store.RunLog(r.Context(), id)
	if err != nil {
		s.fail(w, err)
		return
	}
	from, _ := strconv.Atoi(r.URL.Query().Get("from"))
	if from < 0 || from > len(logText) {
		from = len(logText)
	}
	writeJSON(w, http.StatusOK, map[string]any{"text": logText[from:], "next": len(logText), "status": status, "ended": ended != ""})
}

func (s *Server) logByName(w http.ResponseWriter, r *http.Request) {
	id, err := s.Store.RunByLog(r.Context(), r.URL.Query().Get("host"), r.PathValue("name"))
	if err != nil {
		s.fail(w, err)
		return
	}
	http.Redirect(w, r, "/runs/"+strconv.FormatInt(id, 10), http.StatusFound)
}

func (s *Server) sessions(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	f := store.SessionFilter{Host: q.Get("host"), Project: q.Get("project"), Provider: q.Get("provider"), Model: q.Get("model"), Q: strings.TrimSpace(q.Get("q")), Fleet: q.Get("fleet")}
	list, err := s.Store.Sessions(r.Context(), f)
	if err != nil {
		s.fail(w, err)
		return
	}
	hosts, _ := s.Store.Distinct(r.Context(), "sessions", "host")
	provs, _ := s.Store.Distinct(r.Context(), "sessions", "provider")
	// Group by host, then project, keeping the most recently active group first.
	type group struct {
		Host, Project string
		Sessions      []store.Session
	}
	idx := map[string]int{}
	var groups []*group
	for _, x := range list {
		proj := x.Cwd
		if proj == "" {
			proj = x.Project
		}
		k := x.Host + "\x00" + proj
		i, ok := idx[k]
		if !ok {
			i = len(groups)
			idx[k] = i
			groups = append(groups, &group{Host: x.Host, Project: proj})
		}
		groups[i].Sessions = append(groups[i].Sessions, x)
	}
	s.render(w, "sessions", "layout", struct {
		page
		F         store.SessionFilter
		Groups    []*group
		Count     int
		Hosts     []string
		Providers []string
	}{page{Title: "Sessions", Nav: "sessions", Q: f.Q}, f, groups, len(list), hosts, provs})
}

const pageSize = 400

// item is a transcript block with its tool result folded in.
type item struct {
	store.Message
	Result *store.Message
}

func fold(ms []store.Message) []item {
	var out []item
	uses := map[string]int{}
	for _, m := range ms {
		if m.Kind == "tool_result" && m.ToolUseID != "" {
			if i, ok := uses[m.ToolUseID]; ok && out[i].Result == nil {
				mm := m
				out[i].Result = &mm
				continue
			}
		}
		out = append(out, item{Message: m})
		if m.Kind == "tool_use" && m.ToolUseID != "" {
			uses[m.ToolUseID] = len(out) - 1
		}
	}
	return out
}

func (s *Server) session(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(r)
	if !ok {
		http.NotFound(w, r)
		return
	}
	ctx := r.Context()
	sess, err := s.Store.Session(ctx, id)
	if err != nil {
		s.fail(w, err)
		return
	}
	q := r.URL.Query()
	after, _ := strconv.ParseInt(q.Get("after"), 10, 64)
	before, _ := strconv.ParseInt(q.Get("before"), 10, 64)
	ms, err := s.Store.Messages(ctx, id, after, before, pageSize)
	if err != nil {
		s.fail(w, err)
		return
	}
	var firstID, lastID int64
	if len(ms) > 0 {
		firstID, lastID = ms[0].ID, ms[len(ms)-1].ID
	}
	var hasEarlier, hasLater bool
	if firstID > 0 {
		e, _ := s.Store.Messages(ctx, id, 0, firstID, 1)
		hasEarlier = len(e) > 0
		l, _ := s.Store.Messages(ctx, id, lastID, 0, 1)
		hasLater = len(l) > 0
	}
	if q.Get("embed") != "1" {
		s.markSeen(ctx, "s:"+strconv.FormatInt(id, 10))
	}
	var termID int64
	if s.Agents != nil && closable(sess) {
		if t, ok := s.terminalOf(ctx, sess); ok {
			termID = t.ID
		}
	}
	var subs []store.Session
	var parentID int64
	if sess.ParentUUID == "" {
		subs, _ = s.Store.Subagents(ctx, sess.Host, sess.UUID)
	} else {
		parentID, _ = s.Store.SessionByUUID(ctx, sess.Host, sess.ParentUUID)
	}
	s.render(w, "session", "layout", struct {
		page
		S          store.Session
		Items      []item
		FirstID    int64
		LastID     int64
		HasEarlier bool
		HasLater   bool
		Subagents  []store.Session
		ParentID   int64
		Stats      *insights.SessionStats
		Files      []sessFile
		CanFetch   bool
		CloseErr   string // why the last Close failed
		TermID     int64  // the open hub terminal running it: Close ends that terminal
		View       string // term | chat (view.go)
		VBase      string
	}{page{Title: sess.DisplayTitle(), Nav: "sessions", Embed: q.Get("embed") == "1"}, sess, fold(ms), firstID, lastID, hasEarlier, hasLater, subs, parentID, s.sessionStats(r, id),
		s.sessionFiles(ctx, sess), s.Agents != nil, s.closeError(ctx, sess), termID, viewOf(r), viewLink(r)})
}

// sessionMore returns transcript items after an id as an HTML fragment, for live sessions.
func (s *Server) sessionMore(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(r)
	if !ok {
		http.NotFound(w, r)
		return
	}
	sess, err := s.Store.Session(r.Context(), id)
	if err != nil {
		s.fail(w, err)
		return
	}
	after, _ := strconv.ParseInt(r.URL.Query().Get("after"), 10, 64)
	ms, err := s.Store.Messages(r.Context(), id, after, 0, pageSize)
	if err != nil {
		s.fail(w, err)
		return
	}
	last := after
	if len(ms) > 0 {
		last = ms[len(ms)-1].ID
	}
	w.Header().Set("X-Last-Id", strconv.FormatInt(last, 10))
	w.Header().Set("X-Live", strconv.FormatBool(sess.Live))
	if viewOf(r) == "term" {
		s.render(w, "session", "titems", fold(ms))
		return
	}
	s.render(w, "session", "items", fold(ms))
}

func (s *Server) messageRaw(w http.ResponseWriter, r *http.Request) {
	id, ok := pathID(r)
	if !ok {
		http.NotFound(w, r)
		return
	}
	raw, err := s.Store.MessageRaw(r.Context(), id)
	if err != nil {
		s.fail(w, err)
		return
	}
	w.Header().Set("Content-Type", "text/plain; charset=utf-8")
	_, _ = w.Write([]byte(raw))
}

const searchPageSize = 30

// search answers from the full-text index, or, until the index is built, from a LIKE scan of the store.
func (s *Server) search(w http.ResponseWriter, r *http.Request) {
	qv := r.URL.Query()
	q := strings.TrimSpace(qv.Get("q"))
	pg, _ := strconv.Atoi(qv.Get("page"))
	if pg < 1 {
		pg = 1
	}
	data := struct {
		page
		Host, Type, Sort string
		Hits             []search.Hit
		Total            uint64
		Took             time.Duration
		Hosts, Types     []string
		Building         bool
		Pct              int
		PrevURL, NextURL string
	}{page: page{Title: "Search", Nav: "search", Q: q}, Host: qv.Get("host"), Type: qv.Get("type"), Sort: qv.Get("sort"),
		Types: []string{"message", "session", "run", "event", "chat", "llm"}}
	data.Hosts, _ = s.Store.Distinct(r.Context(), "sessions", "host")
	if q != "" || data.Type != "" {
		start := time.Now()
		ctx, cancel := context.WithTimeout(r.Context(), 30*time.Second)
		defer cancel()
		if s.Index != nil && s.Index.Ready() {
			res, err := s.Index.Search(ctx, search.Request{Q: q, Host: data.Host, Type: data.Type, Newest: data.Sort == "new",
				Page: pg, Size: searchPageSize})
			if err != nil {
				s.fail(w, err)
				return
			}
			data.Hits, data.Total = res.Hits, res.Total
			link := func(p int) string {
				v := url.Values{"q": {q}, "page": {strconv.Itoa(p)}}
				for _, k := range []string{"host", "type", "sort"} {
					if qv.Get(k) != "" {
						v.Set(k, qv.Get(k))
					}
				}
				return "/search?" + v.Encode()
			}
			if pg > 1 {
				data.PrevURL = link(pg - 1)
			}
			if uint64(pg*searchPageSize) < res.Total {
				data.NextURL = link(pg + 1)
			}
		} else if len(q) >= 2 {
			data.Building = s.Index != nil
			if s.Index != nil {
				data.Pct = s.Index.Progress()
			}
			hits, err := s.Store.Search(ctx, q, data.Host, 200)
			if err != nil {
				s.fail(w, err)
				return
			}
			runs, _ := s.Store.Runs(ctx, store.RunFilter{Q: q, Host: data.Host, Limit: 50})
			data.Hits = search.FromStore(q, hits, runs)
			data.Total = uint64(len(data.Hits))
		}
		data.Took = time.Since(start).Round(100 * time.Microsecond)
	}
	s.render(w, "search", "layout", data)
}

func (s *Server) hosts(w http.ResponseWriter, r *http.Request) {
	hs, err := s.Store.Hosts(r.Context())
	if err != nil {
		s.fail(w, err)
		return
	}
	sort.Slice(hs, func(i, j int) bool { return hs[i].LastSeen > hs[j].LastSeen })
	s.render(w, "hosts", "layout", struct {
		page
		Hosts []store.Host
	}{page{Title: "Hosts", Nav: "hosts"}, hs})
}

// sessFile is a file the session wrote, with the hub's copy if it has one.
type sessFile struct {
	store.SessionFile
	Name string
	Kept *store.Asset
}

func (s *Server) sessionFiles(ctx context.Context, sess store.Session) []sessFile {
	fs, err := s.Store.SessionFiles(ctx, sess)
	if err != nil {
		return nil
	}
	var out []sessFile
	for _, f := range fs {
		sf := sessFile{SessionFile: f, Name: filepath.Base(f.Path)}
		if a, err := s.Store.KeptAt(ctx, sess.Host, f.Path); err == nil {
			sf.Kept = &a
		}
		out = append(out, sf)
	}
	return out
}
