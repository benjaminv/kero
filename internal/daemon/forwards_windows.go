package daemon

import (
	"os"
	"os/exec"
)

func ownGroup(*exec.Cmd) {}

// isOrphanForward: Windows has no cheap way to read a process's command
// line here, so a stale forward's ssh is left to end with its connection.
func isOrphanForward(int) bool { return false }

func killForward(pid int) {
	if p, err := os.FindProcess(pid); err == nil {
		p.Kill()
	}
}
