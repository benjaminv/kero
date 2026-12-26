//go:build !windows

package daemon

import (
	"slices"
	"testing"
)

func TestTmuxSocket(t *testing.T) {
	for _, c := range []struct {
		args []string
		want []string
	}{
		{[]string{"tmux", "attach"}, nil},
		{[]string{"tmux", "-L", "work", "new-session", "-A", "-s", "x", "-L", "no"}, []string{"-L", "work"}},
		{[]string{"tmux", "-u", "-Sfoo/sock", "attach"}, []string{"-S", "foo/sock"}},
		{[]string{"tmux", "-2", "-S", "/tmp/s", "-L", "b"}, []string{"-S", "/tmp/s", "-L", "b"}},
	} {
		if got := tmuxSocket(c.args); !slices.Equal(got, c.want) {
			t.Errorf("tmuxSocket(%q) = %q, want %q", c.args, got, c.want)
		}
	}
}

func TestPanePathPutsLysFirstAndDropsAppBundles(t *testing.T) {
	// As a Lys 1.x pane sets it: its bundle first.
	in := "/Applications/Lys.app/Contents/MacOS:/opt/homebrew/bin:/usr/bin:/lys/bin"
	if got, want := panePath(in, "/lys/bin"), "/lys/bin:/opt/homebrew/bin:/usr/bin"; got != want {
		t.Errorf("panePath = %q, want %q", got, want)
	}
}
