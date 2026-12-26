package daemon

import "time"

// tmux has no Windows build: a pane there is never a tmux client.
type tmuxView struct {
	at     time.Time
	pane   string
	title  string
	dir    string
	member int
	screen string
}

func (s *pane) followTmux(int, time.Time) {}

func (s *pane) tmuxShown(time.Time) (tmuxView, bool) { return tmuxView{}, false }

func (d *Daemon) tmuxLoop() {}
