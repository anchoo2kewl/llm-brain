package main

import (
	"path/filepath"
	"testing"
)

func TestProfilesDirUsesHome(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	if profilesDir() != filepath.Join(home, ".profiles") {
		t.Fatal("profiles did not use home")
	}
}
