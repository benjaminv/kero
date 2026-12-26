//go:build !windows

package daemon

import (
	"context"
	"os/exec"
	"strconv"
	"strings"
	"time"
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
}

// tmuxFresh is how long a view stands for the pane's status: past it, the
// client is taken as the program again.
const tmuxFresh = 5 * time.Second

// tmuxEvery is how often a client's server is asked.
const tmuxEvery = 1500 * time.Millisecond

// tmuxSocket returns the arguments that name the server a tmux client
// talks to (-L name or -S path), from the client's command line.
func tmuxSocket(args []string) []string {
	var out []string
	for i := 1; i < len(args); i++ {
		a := args[i]
		switch {
		case (a == "-L" || a == "-S") && i+1 < len(args):
			out = append(out, a, args[i+1])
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
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	tmux := func(a ...string) (string, error) {
		out, err := exec.CommandContext(ctx, "tmux", append(tmuxSocket(args), a...)...).Output()
		return string(out), err
	}
	out, err := tmux("list-clients", "-F", "#{client_pid}\t#{pane_id}\t#{pane_pid}\t#{pane_current_path}\t#{pane_title}")
	if err != nil {
		return tmuxView{}, false
	}
	want := strconv.Itoa(clientPID)
	for _, line := range strings.Split(out, "\n") {
		f := strings.SplitN(line, "\t", 5)
		if len(f) < 5 || f[0] != want {
			continue
		}
		v := tmuxView{at: time.Now(), pane: f[1], dir: f[3], title: f[4]}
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
