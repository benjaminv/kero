//go:build !windows

package cli

import (
	"slices"
	"strings"
	"testing"
)

// --bar, after -L, colours the linked session's bar, last; one that is no
// colour is left out.
func TestTmuxAttachArgv(t *testing.T) {
	argv, err := tmuxAttachArgv([]string{"-L", "work", "--bar", "#3a8f47", "Dc", "2", "%5"})
	if err != nil {
		t.Fatal(err)
	}
	line := strings.Join(argv, " ")
	if argv[1] != "-L" || argv[2] != "work" || !strings.Contains(line, "select-window -t =Dc-lys-") {
		t.Errorf("argv %q", argv)
	}
	if !strings.HasSuffix(line, ": status-style bg=#3a8f47,fg=#ffffff") || !strings.Contains(line, "select-pane -t %5 ;") {
		t.Errorf("the bar is not set last: %q", line)
	}
	argv, err = tmuxAttachArgv([]string{"--bar", "red", "Dc", "2"})
	if err != nil || slices.Contains(argv, "status-style") {
		t.Errorf("a bar that is no colour: %q, %v", argv, err)
	}
	if _, err := tmuxAttachArgv([]string{"--bar", "#3a8f47", "Dc"}); err == nil {
		t.Error("no window index, no error")
	}
}
