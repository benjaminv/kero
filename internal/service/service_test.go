package service

import (
	"strings"
	"testing"

	"kero/internal/proto"
)

// Lys's service is lysd, of its own build, and never Kero's kerod, which
// may run on the same machine.
func TestNameIsLys(t *testing.T) {
	want := "lysd"
	if proto.Name() == "lys-dev" {
		want = "lysd-dev"
	}
	if got := Name(); got != want {
		t.Errorf("Name() = %q, want %q", got, want)
	}
	if strings.Contains(Name(), "kero") || strings.Contains(file(), "kero") {
		t.Errorf("the service is Kero's: %q, %q", Name(), file())
	}
}
