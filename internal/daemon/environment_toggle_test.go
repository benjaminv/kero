package daemon

import (
	"os"
	"path/filepath"
	"slices"
	"testing"
)

func TestEnvironmentOmitsDisabledEntries(t *testing.T) {
	path := filepath.Join(t.TempDir(), "config")
	t.Setenv("LYS_CONFIG", path)
	if err := os.WriteFile(path, []byte("env = LYS_TEST_CHOICE=first\nenv = LYS_TEST_CHOICE=second\nenv-disabled = LYS_TEST_DISABLED=value\n"), 0600); err != nil {
		t.Fatal(err)
	}
	d := &Daemon{dir: t.TempDir()}
	env := d.environment("session", "pane", "sh", nil)
	if !slices.Contains(env, "LYS_TEST_CHOICE=second") || slices.Contains(env, "LYS_TEST_CHOICE=first") || slices.Contains(env, "LYS_TEST_DISABLED=value") {
		t.Fatalf("configured environment does not follow enabled entries")
	}
}
