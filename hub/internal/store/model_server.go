package store

import (
	"net/url"
	"strconv"
	"strings"
	"unicode"
)

// ModelServer describes configuration, not a successful connection or login.
type ModelServer struct {
	Name     string `json:"name"`
	Endpoint string `json:"endpoint"`
}

// ParseModelEndpoint validates a configured endpoint without producing display metadata.
func ParseModelEndpoint(endpoint string) *url.URL {
	if len(endpoint) > 4096 {
		return nil
	}
	u, err := url.Parse(endpoint)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || u.User != nil || u.Opaque != "" {
		return nil
	}
	if port := u.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return nil
		}
	}
	if u.Port() == "" {
		u.Host = strings.TrimSuffix(u.Host, ":")
	}
	return u
}

// NewModelServer keeps only a display name and origin. Credentials and URL paths never leave the host.
func NewModelServer(name, endpoint string) *ModelServer {
	u := ParseModelEndpoint(endpoint)
	if u == nil {
		return nil
	}
	name = strings.TrimSpace(name)
	if name == "" || len(name) > 80 || strings.ContainsFunc(name, unicode.IsControl) {
		name = "Custom server"
	}
	return &ModelServer{Name: name, Endpoint: (&url.URL{Scheme: u.Scheme, Host: u.Host}).String()}
}

func (s *ModelServer) Label() string {
	if s == nil {
		return ""
	}
	return s.Name + " (" + s.Endpoint + ")"
}
