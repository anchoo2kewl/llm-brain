// lan-gateway lets the Brain Hub phone app reach this machine's hub on the home network, for when Tailscale on the
// phone does not connect. The hub has no login, so this program is the lock: TLS with a certificate that the app
// pins, a secret key on each request, and a short list of paths. It refuses everything else.
//
//	lan-gateway entry -names my-mac.local -out FILE   # write the app's addresses; they hold the key
//	lan-gateway serve                                  # listen on this machine's home network addresses
//
// Anyone who has the key controls the terminals of this machine. To change the key, delete the "token" file, start
// the gateway again, and build the app again.
package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/hex"
	"encoding/pem"
	"errors"
	"flag"
	"fmt"
	"io/fs"
	"log"
	"math/big"
	"net"
	"net/http"
	"net/http/httputil"
	"net/netip"
	"net/url"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

// cookie carries the key. A web view cannot add a header to a page's own requests or sockets, but it sends cookies.
const cookie = "bh_lan"

// routes are all that the phone needs for the session list and a terminal. The hub's other pages (settings, keys,
// files, memory, the machine-to-machine API) stay on Tailscale.
var routes = []struct {
	method string
	path   *regexp.Regexp
}{
	{"GET", regexp.MustCompile(`^/api/(cluster/nodes|terminals|events|hub-update/health)$`)},
	{"GET", regexp.MustCompile(`^/healthz$`)},
	{"GET", regexp.MustCompile(`^/static/[A-Za-z0-9._/-]+$`)},
	{"GET", regexp.MustCompile(`^/terminals/[0-9]+(/status|/ws)?$`)},
	{"POST", regexp.MustCompile(`^/terminals/new$`)},
	{"POST", regexp.MustCompile(`^/terminals/[0-9]+/rename$`)},
	{"POST", regexp.MustCompile(`^/api/terminals/[0-9]+/send$`)},
}

const refused = "On the home network, Brain Hub opens only the session list and terminals. Connect Tailscale for this."

func allowed(method string, u *url.URL) bool {
	// RawPath is set when the path has unusual escapes, which the hub could read in another way.
	if u.RawPath != "" || path.Clean(u.Path) != u.Path {
		return false
	}
	for _, r := range routes {
		if r.method == method && r.path.MatchString(u.Path) {
			return true
		}
	}
	return false
}

func homeAddr(a netip.Addr) bool {
	a = a.Unmap()
	return a.IsPrivate() || a.IsLoopback() || a.IsLinkLocalUnicast()
}

// gate checks a request and passes it to the hub. hosts are the Host values that the app uses for this gateway.
func gate(key string, hosts []string, hub *url.URL, lg *log.Logger) http.Handler {
	want := sha256.Sum256([]byte(key))
	proxy := &httputil.ReverseProxy{
		FlushInterval: -1,
		Rewrite: func(r *httputil.ProxyRequest) {
			r.SetURL(hub)
			r.Out.Host = r.In.Host // the hub compares a socket's and a form's Origin with the Host
			r.Out.Header.Set("X-Forwarded-Proto", "https")
			for name := range r.Out.Header {
				if strings.HasPrefix(strings.ToLower(name), "tailscale-") {
					r.Out.Header.Del(name) // the hub's other proxy sets these; a caller must not
				}
			}
			// The hub has no use for the key, so it never gets it.
			others := r.Out.Cookies()
			r.Out.Header.Del("Cookie")
			for _, c := range others {
				if c.Name != cookie {
					r.Out.AddCookie(c)
				}
			}
		},
		ErrorLog: lg,
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, err error) {
			lg.Printf("hub: %s %q: %v", r.Method, r.URL.Path, err)
			http.Error(w, "The hub does not answer.", http.StatusBadGateway)
		},
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		deny := func(status int, text, why string) {
			// Never log a header: the cookie holds the key.
			lg.Printf("refused (%s): %s %s %q", why, r.RemoteAddr, r.Method, r.URL.Path)
			http.Error(w, text, status)
		}
		if from, err := netip.ParseAddrPort(r.RemoteAddr); err != nil || !homeAddr(from.Addr()) {
			deny(http.StatusForbidden, "forbidden", "not a home network address")
			return
		}
		if !slices.Contains(hosts, strings.ToLower(r.Host)) {
			deny(http.StatusForbidden, "forbidden", "unknown host")
			return
		}
		ok := false
		for _, c := range r.CookiesNamed(cookie) {
			got := sha256.Sum256([]byte(c.Value))
			ok = ok || subtle.ConstantTimeCompare(got[:], want[:]) == 1
		}
		if !ok {
			deny(http.StatusUnauthorized, "unauthorized", "no valid key")
			return
		}
		if o := r.Header.Get("Origin"); o != "" && !strings.EqualFold(o, "https://"+r.Host) {
			deny(http.StatusForbidden, "forbidden", "another origin")
			return
		}
		if !allowed(r.Method, r.URL) {
			deny(http.StatusForbidden, refused, "path")
			return
		}
		r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
		proxy.ServeHTTP(w, r)
	})
}

// readOrMake returns the content of a private file. It makes the file first when there is none.
func readOrMake(file string, make func() ([]byte, error)) ([]byte, error) {
	data, err := os.ReadFile(file)
	if !errors.Is(err, fs.ErrNotExist) {
		return data, err
	}
	if data, err = make(); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(file, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
	if err != nil {
		return nil, err
	}
	_, err = f.Write(data)
	if err = errors.Join(err, f.Close()); err != nil {
		os.Remove(file)
		return nil, err
	}
	return data, nil
}

// newIdentity makes a self-signed certificate and its private key, in one PEM text.
func newIdentity() ([]byte, error) {
	private, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 127))
	if err != nil {
		return nil, err
	}
	template := &x509.Certificate{
		SerialNumber: serial,
		Subject:      pkix.Name{CommonName: "Brain Hub LAN gateway"},
		DNSNames:     []string{"brainhub-lan"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().AddDate(0, 0, 820),
		KeyUsage:     x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, template, template, &private.PublicKey, private)
	if err != nil {
		return nil, err
	}
	pkcs8, err := x509.MarshalPKCS8PrivateKey(private)
	if err != nil {
		return nil, err
	}
	return append(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}),
		pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: pkcs8})...), nil
}

func newKey() ([]byte, error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return nil, err
	}
	return []byte(hex.EncodeToString(b) + "\n"), nil
}

type secrets struct {
	certificate tls.Certificate
	pin, key    string // the certificate's SHA-256, and the secret key, both in hex
}

func load(state string) (secrets, error) {
	var s secrets
	if err := os.MkdirAll(state, 0o700); err != nil {
		return s, err
	}
	identity, err := readOrMake(filepath.Join(state, "identity.pem"), newIdentity)
	if err != nil {
		return s, err
	}
	if s.certificate, err = tls.X509KeyPair(identity, identity); err != nil {
		return s, fmt.Errorf("identity.pem: %w", err)
	}
	sum := sha256.Sum256(s.certificate.Certificate[0])
	s.pin = hex.EncodeToString(sum[:])
	key, err := readOrMake(filepath.Join(state, "token"), newKey)
	if err != nil {
		return s, err
	}
	s.key = strings.TrimSpace(string(key))
	if b, err := hex.DecodeString(s.key); err != nil || len(b) != 32 {
		return s, errors.New("the token file does not hold a 32-byte key: delete it to make a new one")
	}
	return s, nil
}

// entry is the text that goes on the hub's line in the app's hubs.txt.
func entry(names []string, port int, s secrets) string {
	var out []string
	for _, n := range names {
		out = append(out, fmt.Sprintf("https://%s:%d#bhpin=%s&bhkey=%s", strings.ToLower(n), port, s.pin, s.key))
	}
	return strings.Join(out, " ")
}

// homeAddresses are the private IPv4 addresses of the wired and Wi-Fi interfaces ("en…"). Tunnels, such as
// Tailscale's, and the bridges of containers and virtual machines are not the home network.
func homeAddresses() ([]string, error) {
	interfaces, err := net.Interfaces()
	if err != nil {
		return nil, err
	}
	var out []string
	for _, i := range interfaces {
		if i.Flags&net.FlagUp == 0 || !strings.HasPrefix(i.Name, "en") {
			continue
		}
		addresses, err := i.Addrs()
		if err != nil {
			return nil, err
		}
		for _, a := range addresses {
			if p, err := netip.ParsePrefix(a.String()); err == nil && p.Addr().Is4() && p.Addr().IsPrivate() {
				out = append(out, p.Addr().String())
			}
		}
	}
	slices.Sort(out)
	return out, nil
}

// hostValues are the Host headers for these names and addresses on this port.
func hostValues(names []string, port int) []string {
	var out []string
	for _, n := range names {
		out = append(out, strings.ToLower(net.JoinHostPort(n, fmt.Sprint(port))))
	}
	return out
}

func list(text string) []string {
	return strings.FieldsFunc(text, func(r rune) bool { return r == ',' || r == ' ' })
}

func run(args []string, lg *log.Logger) error {
	if len(args) == 0 || (args[0] != "serve" && args[0] != "entry") {
		return errors.New("use: lan-gateway serve | lan-gateway entry -names NAMES -out FILE")
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	flags := flag.NewFlagSet(args[0], flag.ContinueOnError)
	state := flags.String("state", filepath.Join(home, ".local", "state", "brain-lan-gateway"), "folder of the certificate and the key")
	port := flags.Int("port", 8788, "port to listen on")
	names := flags.String("names", "", "names and addresses that the app uses for this machine, with commas between them")
	listen := flags.String("listen", "", "addresses to listen on (default: the private addresses of the en* interfaces)")
	hubText := flags.String("hub", "http://127.0.0.1:8787", "the hub on this machine")
	out := flags.String("out", "", "entry: the new file for the app's addresses")
	if err := flags.Parse(args[1:]); err != nil {
		return err
	}
	s, err := load(*state)
	if err != nil {
		return err
	}

	if args[0] == "entry" {
		if len(list(*names)) == 0 || *out == "" {
			return errors.New("entry needs -names and -out")
		}
		// The key goes only into a private file, never to the screen or a log.
		f, err := os.OpenFile(*out, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o600)
		if err != nil {
			return err
		}
		_, err = fmt.Fprintln(f, entry(list(*names), *port, s))
		if err = errors.Join(err, f.Close()); err != nil {
			return err
		}
		lg.Printf("wrote %d addresses to %s", len(list(*names)), *out)
		return nil
	}

	hub, err := url.Parse(*hubText)
	if err != nil {
		return err
	}
	// Whoever reaches the hub through this gateway looks local to it, so it must be this machine's own hub.
	if ip, err := netip.ParseAddr(hub.Hostname()); err != nil || !ip.IsLoopback() || hub.Scheme != "http" {
		return errors.New("-hub must be an http address on loopback")
	}
	auto := *listen == ""
	addresses := list(*listen)
	if auto {
		if addresses, err = homeAddresses(); err != nil {
			return err
		}
	}
	if len(addresses) == 0 {
		return errors.New("this machine has no home network address now")
	}
	hosts := hostValues(append(list(*names), addresses...), *port)
	server := &http.Server{
		Handler:           gate(s.key, hosts, hub, lg),
		TLSConfig:         &tls.Config{Certificates: []tls.Certificate{s.certificate}, MinVersion: tls.VersionTLS13},
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       2 * time.Minute,
		MaxHeaderBytes:    16 << 10,
		ErrorLog:          lg,
		// HTTP/1.1 only: the terminal's socket is an HTTP/1.1 upgrade.
		Protocols: new(http.Protocols),
	}
	server.Protocols.SetHTTP1(true)
	failed := make(chan error, len(addresses))
	for _, a := range addresses {
		l, err := net.Listen("tcp", net.JoinHostPort(a, fmt.Sprint(*port)))
		if err != nil {
			return err
		}
		lg.Printf("listening on %s", l.Addr())
		go func() { failed <- server.ServeTLS(l, "", "") }()
	}
	check := time.NewTicker(30 * time.Second)
	defer check.Stop()
	for {
		select {
		case err := <-failed:
			return err
		case <-check.C:
			if !auto {
				continue
			}
			// The service manager starts the program again, which listens on the new addresses.
			if now, err := homeAddresses(); err == nil && !slices.Equal(now, addresses) {
				return errors.New("the home network addresses changed")
			}
		}
	}
}

func main() {
	lg := log.New(os.Stderr, "lan-gateway ", log.LstdFlags)
	if err := run(os.Args[1:], lg); err != nil {
		lg.Fatal(err)
	}
}
