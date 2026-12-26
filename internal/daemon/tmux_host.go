package daemon

import (
	"context"
	"os"
	"os/exec"
)

// hostTmux names the server whose windows State.Tmux lists: the default
// one, or for tests, the one named by $LYS_TMUX_SERVER (tmux -L).
func hostTmux() []string {
	if n := os.Getenv("LYS_TMUX_SERVER"); n != "" {
		return []string{"-L", n}
	}
	return nil
}

// tmuxCommand runs a tmux command of kerod's own. -u keeps tmux to UTF-8
// whatever kerod's locale: without one, as when the app is opened from
// Finder, tmux prints a format's tabs and non-ASCII characters as "_".
func tmuxCommand(ctx context.Context, bin string, args ...string) *exec.Cmd {
	return exec.CommandContext(ctx, bin, append([]string{"-u"}, args...)...)
}
