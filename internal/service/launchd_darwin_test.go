package service

import (
	"path/filepath"
	"strings"
	"testing"
)

// launchd's agent is sh.lys.lysd, never Kero's sh.kero.kerod.
func TestLabelIsLys(t *testing.T) {
	if got, want := label(), "sh.lys."+Name(); got != want {
		t.Errorf("label() = %q, want %q", got, want)
	}
	if got := filepath.Base(file()); got != label()+".plist" {
		t.Errorf("the agent's file is %q", got)
	}
	if p := plist("/Applications/Lys.app/Contents/MacOS/Lys"); !strings.Contains(p, "<string>"+label()+"</string>") || strings.Contains(p, "kero") {
		t.Errorf("the agent is not Lys's:\n%s", p)
	}
}
