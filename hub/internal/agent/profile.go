package agent

import (
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/anchoo2kewl/llm-brain/hub/internal/store"
)

// A profile is one set of CLI logins on a machine. ~/.profiles/<name>/ holds its Claude Code, Codex and
// login state; the empty name is the default login (~/.claude, ~/.codex). A terminal runs with one profile,
// so two terminals on one machine can use two accounts.

var profileRe = regexp.MustCompile(`^[a-z0-9][a-z0-9_-]{0,30}$`)

// profileVars are the variables that select a CLI's login. A restart removes them from the tmux session
// before it sets the correct ones.
var profileVars = []string{"CLAUDE_CONFIG_DIR", "CODEX_HOME", "GEMINI_CLI_HOME", "ANTHROPIC_BASE_URL", "ANTHROPIC_AUTH_TOKEN", "CPA_API_KEY", "LLM_BRAIN_PROFILE"}

// ValidProfile reports whether name can be a profile name (” is the default login).
func ValidProfile(name string) bool { return name == "" || profileRe.MatchString(name) }

func profilesDir(home string) string { return filepath.Join(home, ".profiles") }

// profileEnv is the environment that makes the CLIs use the profile's logins. The profile's folder must
// exist: a wrong name must not start a CLI with no login.
func profileEnv(name string) ([]string, error) {
	if name == "" {
		return nil, nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return nil, err
	}
	root := filepath.Join(profilesDir(home), name)
	if !profileRe.MatchString(name) || !isDir(root) {
		return nil, fmt.Errorf("no profile %q on this machine (make the folder ~/.profiles/%s, then log in from a terminal that uses it)", name, name)
	}
	claude := filepath.Join(root, ".claude")
	for _, d := range []string{claude, filepath.Join(root, ".codex")} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			return nil, err
		}
	}
	// The profile has its own login and history, but the same skills, rules and settings as the default.
	for _, item := range []string{"plugins", "skills", "commands", "agents", "rules", "settings.json"} {
		src, dst := filepath.Join(home, ".claude", item), filepath.Join(claude, item)
		if _, err := os.Lstat(dst); err == nil {
			continue // the owner's own file or link stays
		}
		if _, err := os.Stat(src); err == nil {
			_ = os.Symlink(src, dst)
		}
	}
	return []string{"CLAUDE_CONFIG_DIR=" + claude, "CODEX_HOME=" + filepath.Join(root, ".codex"), "GEMINI_CLI_HOME=" + root, "LLM_BRAIN_PROFILE=" + name}, nil
}

func isDir(p string) bool {
	st, err := os.Stat(p)
	return err == nil && st.IsDir()
}

// Profiles lists this machine's logins: the default first, then each folder in ~/.profiles.
func Profiles() []store.Profile {
	home, err := os.UserHomeDir()
	if err != nil {
		return nil
	}
	out := []store.Profile{{Claude: claudeLogin(filepath.Join(home, ".claude.json")), Codex: codexLogin(filepath.Join(home, ".codex"))}}
	ds, _ := os.ReadDir(profilesDir(home))
	for _, d := range ds {
		root := filepath.Join(profilesDir(home), d.Name())
		if !profileRe.MatchString(d.Name()) || !isDir(root) {
			continue
		}
		out = append(out, store.Profile{Name: d.Name(), Claude: claudeLogin(filepath.Join(root, ".claude", ".claude.json")),
			Codex: codexLogin(filepath.Join(root, ".codex")), Server: codexServer(filepath.Join(root, ".codex"))})
	}
	return out
}

// claudeLogin is the account in a Claude Code state file (” when nobody is logged in).
func claudeLogin(path string) string {
	var f struct {
		OAuth struct {
			Email string `json:"emailAddress"`
		} `json:"oauthAccount"`
	}
	if b, err := os.ReadFile(path); err == nil {
		if json.Unmarshal(b, &f) != nil {
			return ""
		}
	}
	return f.OAuth.Email
}

// codexLogin is the account of a Codex home: the email in the login token's claims. Only the name is read;
// the token itself goes nowhere.
func codexLogin(dir string) string {
	var f struct {
		Tokens struct {
			ID string `json:"id_token"`
		} `json:"tokens"`
	}
	b, err := os.ReadFile(filepath.Join(dir, "auth.json"))
	if err != nil || json.Unmarshal(b, &f) != nil {
		return ""
	}
	parts := strings.Split(f.Tokens.ID, ".")
	if len(parts) != 3 {
		return ""
	}
	claims, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return ""
	}
	var c struct {
		Email string `json:"email"`
	}
	if json.Unmarshal(claims, &c) != nil {
		return ""
	}
	return c.Email
}

// transcriptRoots are the folders that hold conversation files: the default ones and each profile's.
func transcriptRoots(home string, dirs ...string) []string {
	if len(dirs) == 0 {
		dirs = []string{".claude/projects", ".codex/sessions", ".codex/archived_sessions"}
	}
	roots := []string{home}
	more, _ := filepath.Glob(filepath.Join(profilesDir(home), "*"))
	roots = append(roots, more...)
	var out []string
	for _, r := range roots {
		for _, d := range dirs {
			if real, err := filepath.EvalSymlinks(filepath.Join(r, d)); err == nil {
				out = append(out, real)
			}
		}
	}
	return out
}
