//go:build !windows

package daemon

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"time"

	"kero/internal/proto"
)

// tmuxShow shows a tmux window in a session (proto.TmuxShowParams), as
// Lys 1.x does: through a session of tmux's linked to the window's (a
// group, name-lys-ab12), whose window is the client's own, so that the
// user's other clients of the window's session stay on theirs.
func (d *Daemon) tmuxShow(p proto.TmuxShowParams) (proto.Session, error) {
	if p.Session == "" {
		return proto.Session{}, errors.New("tmux.show: which tmux session?")
	}
	if sess, v, ok := d.tmuxViewer(p.Viewer); ok {
		if err := switchTmux(v, p); err != nil {
			return proto.Session{}, err
		}
		return sess, nil
	}
	bin := tmuxBinary(0, nil)
	if bin == "" {
		return proto.Session{}, errors.New("tmux is not installed")
	}
	linked := linkedName(p.Session)
	cmd := append(append([]string{bin}, hostTmux()...), "new-session", "-t", "="+p.Session, "-s", linked,
		";", "select-window", "-t", "="+linked+":"+strconv.Itoa(p.Index))
	if p.Pane != "" {
		cmd = append(cmd, ";", "select-pane", "-t", p.Pane)
	}
	name := p.Name
	if name == "" {
		name = p.Session
	}
	s, err := d.create(proto.CreateParams{Project: p.Project, Name: name, Dir: p.Dir, Command: cmd})
	if err != nil {
		return proto.Session{}, err
	}
	go keepLinked(bin, hostTmux(), linked)
	return s, nil
}

// tmuxViewer returns a session whose pane is a client of the default
// tmux server, and what it shows: viewer's first.
func (d *Daemon) tmuxViewer(viewer string) (proto.Session, tmuxView, bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	now := time.Now()
	var found *session
	var view tmuxView
	for _, s := range d.sessions {
		for _, pn := range s.panes {
			pn.mu.Lock()
			v, ok := pn.tmuxShown(now)
			pn.mu.Unlock()
			// Only the clients of State.Tmux's server.
			if !ok || !slices.Equal(v.socket, hostTmux()) || v.tty == "" {
				continue
			}
			if found == nil || s.id == viewer {
				found, view = s, v
			}
		}
	}
	if found == nil {
		return proto.Session{}, tmuxView{}, false
	}
	return d.sessionInfo(found), view, true
}

// switchTmux changes the window the client of v shows to p's. A client
// alone on a linked session changes window in place; another moves to a
// new linked session, which tmux deletes once no client shows it.
func switchTmux(v tmuxView, p proto.TmuxShowParams) error {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	// tmux stops at a failed command: without this, new-session -t on a
	// session gone since the list makes a new, empty group of the name.
	args := append([]string{}, v.socket...)
	args = append(args, "has-session", "-t", "="+p.Session)
	linked := ""
	if v.clients == 1 && isLinkedTo(v.session, p.Session) {
		args = append(args, ";", "select-window", "-t", "="+v.session+":"+strconv.Itoa(p.Index))
	} else {
		linked = linkedName(p.Session)
		args = append(args,
			";", "new-session", "-d", "-t", "="+p.Session, "-s", linked,
			";", "select-window", "-t", "="+linked+":"+strconv.Itoa(p.Index),
			";", "switch-client", "-c", v.tty, "-t", "="+linked)
	}
	if p.Pane != "" {
		// Selecting a pane changes its window's, never a session's window.
		args = append(args, ";", "select-pane", "-t", p.Pane)
	}
	if out, err := exec.CommandContext(ctx, v.bin, args...).CombinedOutput(); err != nil {
		return errors.New(strings.TrimSpace(string(out)))
	}
	if linked != "" {
		go keepLinked(v.bin, v.socket, linked)
	}
	return nil
}

// keepLinked has tmux delete a linked session once no client shows it,
// set once a client does: set before, tmux deletes it at once. keep-group
// (tmux 3.4) keeps it while it is the last of its group; older tmux takes
// on.
func keepLinked(bin string, socket []string, linked string) {
	for range 20 {
		time.Sleep(250 * time.Millisecond)
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		out, err := exec.CommandContext(ctx, bin, append(append([]string{}, socket...), "display-message", "-p", "-t", "="+linked+":", "#{session_attached}")...).Output()
		if err == nil && strings.TrimSpace(string(out)) != "0" {
			set := func(v string) error {
				return exec.CommandContext(ctx, bin, append(append([]string{}, socket...), "set-option", "-t", "="+linked+":", "destroy-unattached", v)...).Run()
			}
			if set("keep-group") != nil {
				set("on")
			}
			cancel()
			return
		}
		cancel()
	}
}

// linkedName names a new session linked to session's: session-lys-ab12.
func linkedName(session string) string {
	b := make([]byte, 2)
	rand.Read(b)
	return session + "-lys-" + hex.EncodeToString(b)
}

// isLinkedTo reports whether name is a session Lys or Kero linked to
// session's.
func isLinkedTo(name, session string) bool {
	rest, ok := strings.CutPrefix(name, session)
	return ok && isLinkedSession(name) && (len(rest) == len("-lys-ab12") && strings.HasPrefix(rest, "-lys-") ||
		len(rest) == len("-kero-ab12") && strings.HasPrefix(rest, "-kero-"))
}
