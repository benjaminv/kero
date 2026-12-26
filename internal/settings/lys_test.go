package settings

import (
	"path/filepath"
	"testing"

	"kero/internal/proto"
)

// The configuration file follows proto.Name: lys's, never Kero's.
func TestConfigPathIsLys(t *testing.T) {
	base := t.TempDir()
	t.Setenv("LYS_CONFIG", "")
	t.Setenv("KERO_CONFIG", "/kero/config")
	t.Setenv("XDG_CONFIG_HOME", base)
	if got, want := ConfigPath(), filepath.Join(base, proto.Name(), "config"); got != want {
		t.Errorf("ConfigPath() = %q, want %q", got, want)
	}
	t.Setenv("LYS_CONFIG", filepath.Join(base, "mine"))
	if got := ConfigPath(); got != filepath.Join(base, "mine") {
		t.Errorf("ConfigPath() with LYS_CONFIG = %q", got)
	}
}
