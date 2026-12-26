package shell

import (
	"crypto/rand"
	"encoding/hex"
	"os"
	"os/exec"
)

// Tmux returns the path of tmux: on PATH, else in Homebrew's or the
// system's places, which a service's PATH (launchd's /usr/bin:/bin:…)
// leaves out; "" for none.
func Tmux() string {
	if p, err := exec.LookPath("tmux"); err == nil {
		return p
	}
	for _, p := range []string{"/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux", "/home/linuxbrew/.linuxbrew/bin/tmux"} {
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			return p
		}
	}
	return ""
}

// TmuxLinked names a new tmux session linked to session's, for Lys to
// show one of its windows: session-lys-ab12.
func TmuxLinked(session string) string {
	b := make([]byte, 2)
	rand.Read(b)
	return session + "-lys-" + hex.EncodeToString(b)
}

// TmuxBar is the status-style of a tmux status bar coloured c, #rrggbb,
// with white text; "" for anything else, which tmux is never given.
func TmuxBar(c string) string {
	if len(c) != 7 || c[0] != '#' {
		return ""
	}
	if _, err := hex.DecodeString(c[1:]); err != nil {
		return ""
	}
	return "bg=" + c + ",fg=#ffffff"
}
