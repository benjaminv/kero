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

// isOrphanForward reports whether a process is a forward's ssh whose
// kerod is gone: init's child, run with forwardArgs.
func isOrphanForward(pid int) bool {
	out, err := exec.Command("ps", "-p", strconv.Itoa(pid), "-o", "ppid=,args=").Output()
	if err != nil {
		return false
	}
	ppid, args, _ := strings.Cut(strings.TrimSpace(string(out)), " ")
	return ppid == "1" && strings.Contains(args, forwardArgs)
}

func killForward(pid int) { syscall.Kill(-pid, syscall.SIGTERM) }
