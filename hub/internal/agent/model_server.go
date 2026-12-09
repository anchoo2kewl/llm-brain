package agent

import (
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"unicode"

	"github.com/BurntSushi/toml"
	"github.com/anchoo2kewl/llm-brain/hub/internal/store"
)

// codexServer reads display metadata only. It never runs authentication commands or probes endpoints.
func codexServer(dir string) *store.ModelServer {
	name, endpoint, _, err := codexProvider(dir)
	if err != nil {
		return nil
	}
	return store.NewModelServer(name, endpoint)
}

func codexProvider(dir string) (string, string, string, error) {
	path := filepath.Join(dir, "config.toml")
	info, err := os.Stat(path)
	if err != nil {
		return "", "", "", err
	}
	if !info.Mode().IsRegular() {
		return "", "", "", fmt.Errorf("not a regular config")
	}
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err != nil {
		return "", "", "", err
	}
	defer f.Close()
	info, err = f.Stat()
	if err != nil {
		return "", "", "", err
	}
	if !info.Mode().IsRegular() {
		return "", "", "", fmt.Errorf("not a regular config")
	}
	const limit = 256 << 10
	data, err := io.ReadAll(io.LimitReader(f, limit+1))
	if err != nil {
		return "", "", "", err
	}
	if len(data) > limit {
		return "", "", "", fmt.Errorf("config too large")
	}
	var cfg struct {
		Provider  string `toml:"model_provider"`
		Providers map[string]struct {
			Name string `toml:"name"`
			URL  string `toml:"base_url"`
		} `toml:"model_providers"`
	}
	if _, err := toml.Decode(string(data), &cfg); err != nil {
		return "", "", "", fmt.Errorf("invalid config")
	}
	switch cfg.Provider {
	case "", "openai", "ollama", "lmstudio":
		return "", "", "", nil
	}
	if strings.ContainsFunc(cfg.Provider, unicode.IsControl) {
		return "", "", "", fmt.Errorf("invalid provider identifier")
	}
	provider, ok := cfg.Providers[cfg.Provider]
	if !ok {
		return "", "", "", nil
	}
	if provider.Name == "" {
		provider.Name = cfg.Provider
	}
	return provider.Name, provider.URL, cfg.Provider, nil
}

func profileModelProvider(o TermOpen) (string, error) {
	if o.Provider != "codex" || o.Profile == "" {
		return "", nil
	}
	if !ValidProfile(o.Profile) {
		return "", fmt.Errorf("invalid profile configuration")
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", fmt.Errorf("cannot read profile configuration")
	}
	_, endpoint, id, err := codexProvider(filepath.Join(profilesDir(home), o.Profile, ".codex"))
	if errors.Is(err, os.ErrNotExist) {
		return "", nil
	}
	if err != nil {
		return "", fmt.Errorf("cannot read profile configuration")
	}
	if endpoint == "" {
		return "", nil
	}
	u, err := url.Parse(endpoint)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" || u.Opaque != "" || u.User != nil || len(endpoint) > 4096 {
		return "", fmt.Errorf("cannot read profile configuration")
	}
	if port := u.Port(); port != "" {
		if n, err := strconv.ParseUint(port, 10, 16); err != nil || n == 0 {
			return "", fmt.Errorf("cannot read profile configuration")
		}
	}
	return id, nil
}
