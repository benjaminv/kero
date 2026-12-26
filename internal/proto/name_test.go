package proto

import (
	"path/filepath"
	"strings"
	"testing"
)

// Lys's directories, socket and names are its own: never Kero's, which may
// be installed beside it.
func TestNameIsLys(t *testing.T) {
	if AppName != "Lys" || Command != "lys" {
		t.Errorf("AppName %q, Command %q", AppName, Command)
	}
	if n := Name(); n != "lys" && n != "lys-dev" {
		t.Errorf("Name() = %q, want lys or lys-dev", n)
	}
	t.Setenv("LYS_HOME", "")
	t.Setenv("LYS_SOCKET", "")
	if d := Dir(); filepath.Base(d) != Name() || strings.Contains(strings.ToLower(d), "kero") {
		t.Errorf("Dir() = %q", d)
	}
	if s := SocketPath(); strings.Contains(strings.ToLower(s), "kero") && !strings.HasSuffix(s, "kerod.sock") {
		t.Errorf("SocketPath() = %q", s)
	}
	home := t.TempDir()
	t.Setenv("LYS_HOME", home)
	t.Setenv("KERO_HOME", "/kero/home")
	if d := Dir(); d != home {
		t.Errorf("Dir() with LYS_HOME = %q, want %q", d, home)
	}
	t.Setenv("LYS_SOCKET", filepath.Join(home, "l.sock"))
	t.Setenv("KERO_SOCKET", "/kero/kerod.sock")
	if s := SocketPath(); s != filepath.Join(home, "l.sock") {
		t.Errorf("SocketPath() with LYS_SOCKET = %q", s)
	}
}
