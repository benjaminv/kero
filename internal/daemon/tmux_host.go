package daemon

import "os"

// hostTmux names the server whose windows State.Tmux lists: the default
// one, or for tests, the one named by $LYS_TMUX_SERVER (tmux -L).
func hostTmux() []string {
	if n := os.Getenv("LYS_TMUX_SERVER"); n != "" {
		return []string{"-L", n}
	}
	return nil
}
