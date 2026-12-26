package daemon

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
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

// A pane's programs learn their Lys session and pane, and nothing of a
// Kero pane that Lys may have been started from.
func TestEnvironmentIsLys(t *testing.T) {
	t.Setenv("LYS_CONFIG", filepath.Join(t.TempDir(), "config"))
	for _, k := range []string{"SESSION", "PANE", "SOCKET", "HOST"} {
		t.Setenv("KERO"+"_"+k, "of-kero")
	}
	d := &Daemon{dir: t.TempDir()}
	env := d.environment("session", "pane", "sh", nil)
	if !slices.Contains(env, "LYS_SESSION=session") || !slices.Contains(env, "LYS_PANE=pane") {
		t.Errorf("no LYS_SESSION and LYS_PANE in %q", env)
	}
	for _, kv := range env {
		if strings.HasPrefix(kv, "KERO") {
			t.Errorf("a pane has Kero's %s", kv)
		}
	}
}

// Nor of a Lys 1.x pane: its automation and its bundle's `lys` stay out.
func TestEnvironmentLeavesLys1Out(t *testing.T) {
	t.Setenv("LYS_CONFIG", filepath.Join(t.TempDir(), "config"))
	for _, k := range []string{"LYS_AUTOMATION", "LYS_AUTOMATION_HELP", "LYS_AUTOMATION_SKILL", "LYS_INTEGRATION_ID", "LYS_TEST_HOME"} {
		t.Setenv(k, "of-lys-1")
	}
	t.Setenv("PATH", "/Applications/Lys.app/Contents/MacOS:/usr/bin")
	d := &Daemon{dir: t.TempDir()}
	for _, kv := range d.environment("session", "pane", "sh", nil) {
		if strings.Contains(kv, "of-lys-1") || strings.HasPrefix(kv, "PATH=") && strings.Contains(kv, "Lys.app") {
			t.Errorf("a pane inherits %s", kv)
		}
	}
}
