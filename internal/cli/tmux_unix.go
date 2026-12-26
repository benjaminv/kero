//go:build !windows

package cli

import (
	"errors"
	"os"
	"syscall"

	"kero/internal/shell"
)

// tmuxAttach is `lys __tmux [-L server] [--bar #rrggbb] <session> <index>
// [pane]`, which a session kerod's tmux.show starts runs: it shows the
// window through a new session of tmux's linked to session's, named anew
// each run, so that the window's other clients stay on theirs. --bar
// colours that session's status bar, the user's others keeping theirs.
func tmuxAttach(args []string) error {
	argv, err := tmuxAttachArgv(args)
	if err != nil {
		return err
	}
	bin := shell.Tmux()
	if bin == "" {
		return errors.New("tmux is not installed")
	}
	return syscall.Exec(bin, argv, os.Environ())
}

// tmuxAttachArgv is tmux's command line for tmuxAttach's arguments.
func tmuxAttachArgv(args []string) ([]string, error) {
	var socket []string
	if len(args) >= 2 && args[0] == "-L" {
		socket, args = args[:2], args[2:]
	}
	style := ""
	if len(args) >= 2 && args[0] == "--bar" {
		style, args = shell.TmuxBar(args[1]), args[2:]
	}
	if len(args) < 2 {
		return nil, usageErr("lys __tmux [-L server] [--bar #rrggbb] <session> <index> [pane]")
	}
	session, index := args[0], args[1]
	linked := shell.TmuxLinked(session)
	argv := append([]string{"tmux"}, socket...)
	// tmux stops at a failed command: without this, new-session -t on a
	// session gone makes a new, empty group of the name.
	argv = append(argv, "has-session", "-t", "="+session,
		";", "new-session", "-t", "="+session, "-s", linked,
		";", "select-window", "-t", "="+linked+":"+index)
	if len(args) > 2 {
		argv = append(argv, ";", "select-pane", "-t", args[2])
	}
	// Last, so that tmux stops at nothing that matters should it fail.
	if style != "" {
		argv = append(argv, ";", "set-option", "-t", "="+linked+":", "status-style", style)
	}
	return argv, nil
}
