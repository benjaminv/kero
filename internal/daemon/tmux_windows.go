package daemon

import (
	"errors"
	"time"

	"kero/internal/proto"
)

// tmux has no Windows build: a pane there is never a tmux client.
type tmuxView struct {
	at      time.Time
	pane    string
	title   string
	dir     string
	member  int
	screen  string
	tty     string
	session string
	clients int
	bin     string
	socket  []string
}

func (s *pane) followTmux(int, time.Time) {}

func (s *pane) tmuxShown(time.Time) (tmuxView, bool) { return tmuxView{}, false }

func (d *Daemon) tmuxLoop() {}

func (d *Daemon) tmuxShow(proto.TmuxShowParams) (proto.Session, error) {
	return proto.Session{}, errors.New("tmux is not supported on Windows")
}

func (d *Daemon) tmuxNew(proto.TmuxNewParams) (proto.Session, error) {
	return proto.Session{}, errors.New("tmux is not supported on Windows")
}

func (d *Daemon) tmuxSession(proto.TmuxSessionParams) error {
	return errors.New("tmux is not supported on Windows")
}

func (d *Daemon) tmuxWindow(proto.TmuxWindowParams) error {
	return errors.New("tmux is not supported on Windows")
}
