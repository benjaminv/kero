package daemon

import (
	"os"
	"os/exec"
	"strconv"
	"strings"
)

func ownGroup(*exec.Cmd) {}

func isSSH(pid int) bool {
	out, err := exec.Command("tasklist", "/FI", "PID eq "+strconv.Itoa(pid), "/NH").Output()
	return err == nil && strings.Contains(strings.ToLower(string(out)), "ssh.exe")
}

func killForward(pid int) {
	if p, err := os.FindProcess(pid); err == nil {
		p.Kill()
	}
}
