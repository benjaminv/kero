//go:build !windows

package daemon

import (
	"context"
	"os"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
	"time"

	"kero/internal/shell"
)

// A pane whose program is a tmux client shows what tmux shows: the
// program, directory, title and screen of the tmux pane the client is
// on, which the client's own process tells nothing of. kerod asks the
// client's tmux server for them, beside the pane's tick, so that a
// session in tmux has its agent's status and directory as one run
// directly does.

// tmuxView is what the tmux server tells of the pane a client shows.
type tmuxView struct {
	at     time.Time
	pane   string // tmux's pane id, as %3
	title  string
	dir    string
	member int // a process of the pane's foreground job, 0 for its shell
	screen string
	// The client's terminal and tmux session, with how many clients show
	// that session, and how to reach its server: for tmux.show to change
	// the window the client shows.
	tty     string
	session string
	clients int
	bin     string
	socket  []string
}

// tmuxFresh is how long a view stands for the pane's status: past it, the
// client is taken as the program again.
const tmuxFresh = 5 * time.Second

// tmuxEvery is how often a client's server is asked.
const tmuxEvery = 1500 * time.Millisecond

// tmuxSocket returns the arguments that name the server a tmux client
// talks to (-L name or -S path), from the client's command line. A client
// started with TMUX_TMPDIR talks to a socket in a directory kerod cannot
// tell, as it does not have the client's environment: that client's
// server is not found, and the pane shows the client as its program.
func tmuxSocket(args []string) []string {
	var out []string
	for i := 1; i < len(args); i++ {
		a := args[i]
		switch {
		case (a == "-L" || a == "-S") && i+1 < len(args):
			out = append(out, a, args[i+1])
			i++
		case (a == "-c" || a == "-f" || a == "-T") && i+1 < len(args):
			// Options with an argument, which is not the command.
			i++
		case len(a) > 2 && (strings.HasPrefix(a, "-L") || strings.HasPrefix(a, "-S")):
			out = append(out, a[:2], a[2:])
		case !strings.HasPrefix(a, "-"):
			// The command, as attach or new-session: what follows is its.
			return out
		}
	}
	return out
}

// probeTmux asks the server of the tmux client clientPID, whose command
// line is args, what it shows.
func probeTmux(clientPID int, args []string) (tmuxView, bool) {
	bin := tmuxBinary(clientPID, args)
	if bin == "" {
		return tmuxView{}, false
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	tmux := func(a ...string) (string, error) {
		out, err := exec.CommandContext(ctx, bin, append(tmuxSocket(args), a...)...).Output()
		return string(out), err
	}
	out, err := tmux("list-clients", "-F", "#{client_pid}\t#{pane_id}\t#{pane_pid}\t#{client_tty}\t#{session_name}\t#{session_attached}\t#{pane_current_path}\t#{pane_title}")
	if err != nil {
		return tmuxView{}, false
	}
	want := strconv.Itoa(clientPID)
	for _, line := range strings.Split(out, "\n") {
		f := strings.SplitN(line, "\t", 8)
		if len(f) < 8 || f[0] != want {
			continue
		}
		v := tmuxView{at: time.Now(), pane: f[1], tty: f[3], session: f[4], dir: f[6], title: f[7], bin: bin, socket: tmuxSocket(args)}
		v.clients, _ = strconv.Atoi(f[5])
		if shell, err := strconv.Atoi(f[2]); err == nil {
			v.member = foregroundOf(ctx, shell)
		}
		if screen, err := tmux("capture-pane", "-p", "-t", v.pane); err == nil {
			v.screen = screen
		}
		return v, true
	}
	return tmuxView{}, false
}

// tmuxBinary returns the tmux program of the client clientPID: its own
// executable where the system tells it, so that its server's version is
// asked; else tmux on kerod's PATH, or in Homebrew's and the system's
// places, which a service's PATH (launchd's /usr/bin:/bin:…) leaves out.
func tmuxBinary(clientPID int, args []string) string {
	if runtime.GOOS == "linux" {
		if exe, err := os.Readlink("/proc/" + strconv.Itoa(clientPID) + "/exe"); err == nil {
			return exe
		}
	}
	if len(args) > 0 && strings.HasPrefix(args[0], "/") {
		if st, err := os.Stat(args[0]); err == nil && !st.IsDir() {
			return args[0]
		}
	}
	return shell.Tmux()
}

// foregroundOf returns a process of the foreground job of the terminal
// shell runs in, 0 while the shell itself is in front.
func foregroundOf(ctx context.Context, shell int) int {
	out, err := exec.CommandContext(ctx, "ps", "-o", "tpgid=", "-p", strconv.Itoa(shell)).Output()
	if err != nil {
		return 0
	}
	pg, err := strconv.Atoi(strings.TrimSpace(string(out)))
	if err != nil || pg <= 0 || pg == shell {
		return 0
	}
	if m, ok := groupMember(pg); ok {
		return m
	}
	return 0
}

// followTmux starts asking the server of the tmux client member, when it
// is due and no ask is under way; s.mu is held.
func (s *pane) followTmux(member int, now time.Time) {
	if s.tmuxAsking || now.Sub(s.tmuxAsked) < tmuxEvery {
		return
	}
	s.tmuxAsking, s.tmuxAsked = true, now
	args := procArgs(member)
	go func() {
		v, ok := probeTmux(member, args)
		s.mu.Lock()
		defer s.mu.Unlock()
		s.tmuxAsking = false
		if !ok {
			return
		}
		if v.session != s.tmuxKept && isLysLinked(v.session) {
			// A session Lys linked to show a window: tmux deletes it once
			// no client shows it, set now that this one does (set before
			// a client attached, tmux would delete it at once).
			s.tmuxKept = v.session
			go keepLinked(v.bin, v.socket, v.session)
		}
		if v.screen != s.tmux.screen || v.title != s.tmux.title {
			// What the screen shows may have changed: look again.
			s.looked = false
		}
		s.tmux = v
	}()
}

// tmuxShown returns the view of the tmux pane the client shows, while it
// is fresh; s.mu is held.
func (s *pane) tmuxShown(now time.Time) (tmuxView, bool) {
	if s.tmux.at.IsZero() || now.Sub(s.tmux.at) > tmuxFresh {
		return tmuxView{}, false
	}
	return s.tmux, true
}
