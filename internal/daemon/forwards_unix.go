//go:build !windows

package daemon

import (
	"os/exec"
	"strconv"
	"strings"
	"syscall"
)

// ownGroup gives a forward's ssh a process group of its own, which a
// stale one is ended by.
func ownGroup(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
	setDeathSignal(cmd.SysProcAttr)
}

// isSSH reports whether a process runs ssh.
func isSSH(pid int) bool {
	out, err := exec.Command("ps", "-p", strconv.Itoa(pid), "-o", "comm=").Output()
	if err != nil {
		return false
	}
	name := strings.TrimSpace(string(out))
	return name == "ssh" || strings.HasSuffix(name, "/ssh")
}

func killForward(pid int) { syscall.Kill(-pid, syscall.SIGTERM) }
