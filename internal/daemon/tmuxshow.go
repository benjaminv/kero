//go:build !windows

package daemon

import (
	"context"
	"errors"
	"fmt"
	"log"
	"slices"
	"strconv"
	"strings"
	"time"

	"kero/internal/proto"
	"kero/internal/shell"
)

// tmuxShow shows a tmux window in a session (proto.TmuxShowParams), as
// Lys 1.x does: through a session of tmux's linked to the window's (a
// group, name-lys-ab12), whose window is the client's own, so that the
// user's other clients of the window's session stay on theirs.
func (d *Daemon) tmuxShow(p proto.TmuxShowParams) (proto.Session, error) {
	if p.Session == "" {
		return proto.Session{}, errors.New("tmux.show: which tmux session?")
	}
	name := p.Name
	if name == "" {
		name = p.Session
	}
	if sess, pn, v, ok := d.tmuxViewer(p.Viewer); ok {
		if err := switchTmux(v, p); err != nil {
			return proto.Session{}, err
		}
		d.tmuxRename(sess.ID, "", name)
		// A restore shows the window shown last.
		pn.mu.Lock()
		if len(pn.info.Command) > 1 && pn.info.Command[1] == "__tmux" {
			pn.info.Command = d.tmuxCommand(p)
		}
		pn.mu.Unlock()
		d.save()
		return sess, nil
	}
	if tmuxBinary(0, nil) == "" {
		return proto.Session{}, errors.New("tmux is not installed")
	}
	// A view that never became a client, as on a host too slow or asleep
	// to attach yet, or whose client failed or left, gives way to this
	// one: clicks then never stack up sessions.
	for _, id := range d.idleTmuxViews(p.Viewer) {
		if err := d.removeSession(id); err != nil {
			log.Printf("tmux.show: closing view %s: %v", id, err)
		}
	}
	// lys __tmux names the linked session anew each run, as a restored
	// session runs its command again.
	// The sidebar lists the window in its tmux group, not in a project:
	// a project made for its folder would show empty after.
	project := p.Project
	if project == "" {
		d.mu.Lock()
		if len(d.projects) > 0 {
			project = d.projects[0].ID
		}
		d.mu.Unlock()
	}
	s, err := d.create(proto.CreateParams{Project: project, Name: name, Dir: p.Dir, Command: d.tmuxCommand(p)})
	if err != nil {
		return proto.Session{}, err
	}
	d.tmuxRename(s.ID, name, name)
	return s, nil
}

// idleTmuxViews are the sessions tmux.show started (every pane lys
// __tmux) that are no client of State.Tmux's server now: viewer, the one
// the app shows, whatever its age; another once it had time to become one
// or ended, so that one just made, or restored, keeps its name.
func (d *Daemon) idleTmuxViews(viewer string) []string {
	d.mu.Lock()
	defer d.mu.Unlock()
	now := time.Now()
	var ids []string
	for _, s := range d.sessions {
		view := len(s.panes) > 0
		for _, pn := range s.panes {
			pn.mu.Lock()
			_, client := pn.tmuxShown(now)
			cmd := pn.info.Command
			young := now.Sub(time.UnixMilli(pn.info.Created)) < tmuxViewGrace && pn.info.Status != proto.Exited
			pn.mu.Unlock()
			if client || len(cmd) < 2 || cmd[1] != "__tmux" || young && s.id != viewer {
				view = false
				break
			}
		}
		if view {
			ids = append(ids, s.id)
		}
	}
	return ids
}

// tmuxViewGrace is how long a new view has to become a client of tmux.
const tmuxViewGrace = 20 * time.Second

// tmuxCommand is the command of a pane that shows p's window.
func (d *Daemon) tmuxCommand(p proto.TmuxShowParams) []string {
	cmd := append([]string{d.exe, "__tmux"}, hostTmux()...)
	if shell.TmuxBar(p.Bar) != "" {
		cmd = append(cmd, "--bar", p.Bar)
	}
	cmd = append(cmd, p.Session, strconv.Itoa(p.Index))
	if p.Pane != "" {
		cmd = append(cmd, p.Pane)
	}
	return cmd
}

// tmuxRename names a session showing a tmux window after it: as given,
// when from is not "", else only while the session has the name tmux.show
// gave it, so that a name the user chose stays.
func (d *Daemon) tmuxRename(id, from, name string) {
	d.mu.Lock()
	s := d.findSessionLocked(id)
	if s == nil || from == "" && (s.tmuxName == "" || s.name != s.tmuxName) {
		d.mu.Unlock()
		return
	}
	s.name, s.tmuxName = name, name
	d.mu.Unlock()
	d.changed()
	d.save()
}

// tmuxNew makes a window in a tmux session of the host, the session too
// if there is none, and shows it (proto.TmuxNewParams).
func (d *Daemon) tmuxNew(p proto.TmuxNewParams) (proto.Session, error) {
	bin := tmuxBinary(0, nil)
	if bin == "" {
		return proto.Session{}, errors.New("tmux is not installed")
	}
	session := tmuxSessionName(p.Session)
	dir := expandHome(p.Dir)
	if dir == "" {
		dir = proto.Home()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	tmux := func(a ...string) (string, error) {
		out, err := tmuxCommand(ctx, bin, append(hostTmux(), a...)...).CombinedOutput()
		return strings.TrimSpace(string(out)), err
	}
	const format = "#{window_index}\t#{pane_id}"
	var out string
	var err error
	if _, has := tmux("has-session", "-t", "="+session); has == nil {
		out, err = tmux("new-window", "-d", "-P", "-F", format, "-t", "="+session+":", "-c", dir)
	} else {
		out, err = tmux("new-session", "-d", "-P", "-F", format, "-s", session, "-c", dir)
	}
	if err != nil {
		return proto.Session{}, fmt.Errorf("tmux: %s", out)
	}
	index, pane, _ := strings.Cut(out, "\t")
	i, err := strconv.Atoi(index)
	if err != nil {
		return proto.Session{}, fmt.Errorf("tmux: %s", out)
	}
	if run := strings.TrimSpace(p.Run); run != "" {
		if out, err := tmux("send-keys", "-t", pane, "-l", "--", run, ";", "send-keys", "-t", pane, "Enter"); err != nil {
			return proto.Session{}, fmt.Errorf("tmux: %s", out)
		}
	}
	return d.tmuxShow(proto.TmuxShowParams{Session: session, Index: i, Pane: pane, Name: session, Dir: dir, Project: p.Project, Viewer: p.Viewer})
}

// tmuxWindow renames or closes the window of a pane of State.Tmux's
// server (proto.TmuxWindowParams).
func (d *Daemon) tmuxWindow(p proto.TmuxWindowParams) error {
	if !strings.HasPrefix(p.Pane, "%") {
		return fmt.Errorf("tmux.window: %q is no tmux pane", p.Pane)
	}
	bin := tmuxBinary(0, nil)
	if bin == "" {
		return errors.New("tmux is not installed")
	}
	var args []string
	switch p.Action {
	case "rename":
		name := strings.TrimSpace(p.Name)
		if name == "" {
			return errors.New("tmux.window: no name")
		}
		// A name such as -x is no option.
		args = []string{"rename-window", "-t", p.Pane, "--", name}
	case "close":
		args = []string{"kill-window", "-t", p.Pane}
	case "move":
		to := strings.TrimSpace(p.Name)
		if to == "" {
			return errors.New("tmux.window: no session to move to")
		}
		// To the end of the session, at the next free index.
		args = []string{"move-window", "-s", p.Pane, "-t", "=" + to + ":"}
	case "place":
		if !strings.HasPrefix(p.Target, "%") || p.Target == p.Pane {
			return fmt.Errorf("tmux.window: %q is no other tmux pane", p.Target)
		}
		// move-window takes windows, not panes: their ids, which stay as
		// the indexes around them shift.
		src, err := d.tmuxWindowID(bin, p.Pane)
		if err != nil {
			return err
		}
		dst, err := d.tmuxWindowID(bin, p.Target)
		if err != nil {
			return err
		}
		if src == dst {
			return nil
		}
		side := "-a"
		if p.Before {
			side = "-b"
		}
		args = []string{"move-window", side, "-s", src, "-t", dst}
	default:
		return fmt.Errorf("tmux.window: no action %q (rename, close, move, place)", p.Action)
	}
	return d.runTmux(bin, args)
}

// tmuxWindowID returns the id (@n) of the window of a tmux pane.
func (d *Daemon) tmuxWindowID(bin, pane string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	out, err := tmuxCommand(ctx, bin, append(hostTmux(), "display-message", "-p", "-t", pane, "#{window_id}")...).Output()
	id := strings.TrimSpace(string(out))
	if err != nil || !strings.HasPrefix(id, "@") {
		return "", fmt.Errorf("tmux: no window of pane %s", pane)
	}
	return id, nil
}

// runTmux runs a tmux command on State.Tmux's server, then lists its
// windows anew, for the sidebar to show the change at once.
func (d *Daemon) runTmux(bin string, args []string) error {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if out, err := tmuxCommand(ctx, bin, append(hostTmux(), args...)...).CombinedOutput(); err != nil {
		return fmt.Errorf("tmux: %s", strings.TrimSpace(string(out)))
	}
	ws := listTmux()
	d.mu.Lock()
	d.tmuxWindows = ws
	d.mu.Unlock()
	d.changed()
	return nil
}

// tmuxSession renames or kills a tmux session of State.Tmux's server
// (proto.TmuxSessionParams).
func (d *Daemon) tmuxSession(p proto.TmuxSessionParams) error {
	bin := tmuxBinary(0, nil)
	if bin == "" {
		return errors.New("tmux is not installed")
	}
	if strings.TrimSpace(p.Session) == "" {
		return errors.New("tmux.session: no session")
	}
	switch p.Action {
	case "rename":
		name := tmuxSessionName(p.Name)
		if strings.TrimSpace(p.Name) == "" {
			return errors.New("tmux.session: no name")
		}
		return d.runTmux(bin, []string{"rename-session", "-t", "=" + p.Session, "--", name})
	case "kill":
		// The linked sessions Lys shows its windows in hold them too:
		// they go with it.
		ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		out, err := tmuxCommand(ctx, bin, append(hostTmux(), "list-sessions", "-F", "#{session_name}\t#{session_group}")...).Output()
		cancel()
		if err != nil {
			return fmt.Errorf("tmux: %v", err)
		}
		group := ""
		names := map[string]string{}
		for _, line := range strings.Split(strings.TrimSpace(string(out)), "\n") {
			n, g, _ := strings.Cut(line, "\t")
			names[n] = g
			if n == p.Session {
				group = g
			}
		}
		if _, ok := names[p.Session]; !ok {
			return fmt.Errorf("tmux: no session %s", p.Session)
		}
		args := []string{"kill-session", "-t", "=" + p.Session}
		for n, g := range names {
			if n != p.Session && group != "" && g == group && isLinkedSession(n) {
				args = append(args, ";", "kill-session", "-t", "="+n)
			}
		}
		return d.runTmux(bin, args)
	}
	return fmt.Errorf("tmux.session: no action %q (rename, kill)", p.Action)
}

// tmuxSessionName makes a name tmux takes for a session: it gives . and :
// meanings of their own.
func tmuxSessionName(name string) string {
	name = strings.Map(func(r rune) rune {
		if r == '.' || r == ':' || r < ' ' {
			return '-'
		}
		return r
	}, strings.TrimSpace(name))
	if name == "" {
		return "lys"
	}
	return name
}

// tmuxViewer returns a session whose pane is a client of State.Tmux's
// server, and what it shows: viewer's, whatever started its client; else
// the first one tmux.show started (lys __tmux). A client the user started
// by hand in another session is left where it is.
func (d *Daemon) tmuxViewer(viewer string) (proto.Session, *pane, tmuxView, bool) {
	d.mu.Lock()
	defer d.mu.Unlock()
	now := time.Now()
	var found *session
	var foundPane *pane
	var view tmuxView
	for _, s := range d.sessions {
		for _, pn := range s.panes {
			pn.mu.Lock()
			v, ok := pn.tmuxShown(now)
			ours := len(pn.info.Command) > 1 && pn.info.Command[1] == "__tmux"
			pn.mu.Unlock()
			// Only the clients of State.Tmux's server.
			if !ok || !slices.Equal(v.socket, hostTmux()) || v.tty == "" {
				continue
			}
			if s.id == viewer {
				return d.sessionInfo(s), pn, v, true
			}
			if found == nil && ours {
				found, foundPane, view = s, pn, v
			}
		}
	}
	if found == nil {
		return proto.Session{}, nil, tmuxView{}, false
	}
	return d.sessionInfo(found), foundPane, view, true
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
	target := v.session
	if v.clients == 1 && isLinkedTo(v.session, p.Session) {
		args = append(args, ";", "select-window", "-t", "="+v.session+":"+strconv.Itoa(p.Index))
	} else {
		target = shell.TmuxLinked(p.Session)
		args = append(args,
			";", "new-session", "-d", "-t", "="+p.Session, "-s", target,
			";", "select-window", "-t", "="+target+":"+strconv.Itoa(p.Index),
			";", "switch-client", "-c", v.tty, "-t", "="+target)
	}
	if p.Pane != "" {
		// Selecting a pane changes its window's, never a session's window.
		args = append(args, ";", "select-pane", "-t", p.Pane)
	}
	// Last, so that tmux stops at nothing that matters should it fail.
	if style := shell.TmuxBar(p.Bar); style != "" {
		args = append(args, ";", "set-option", "-t", "="+target+":", "status-style", style)
	}
	if out, err := tmuxCommand(ctx, v.bin, args...).CombinedOutput(); err != nil {
		return errors.New(strings.TrimSpace(string(out)))
	}
	return nil
}

// keepLinked has tmux delete a linked session once no client shows it.
// keep-group (tmux 3.4) keeps it while it is the last of its group; older
// tmux takes on.
func keepLinked(bin string, socket []string, linked string) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	set := func(v string) error {
		return tmuxCommand(ctx, bin, append(append([]string{}, socket...), "set-option", "-t", "="+linked+":", "destroy-unattached", v)...).Run()
	}
	if set("keep-group") != nil {
		set("on")
	}
}

// isLysLinked reports whether a session is one Lys linked to another's
// (name-lys-ab12), which tmux.show makes.
func isLysLinked(name string) bool {
	i := strings.LastIndex(name, "-lys-")
	return i > 0 && isLinkedSession(name)
}

// isLinkedTo reports whether name is a session Lys or Kero linked to
// session's.
func isLinkedTo(name, session string) bool {
	rest, ok := strings.CutPrefix(name, session)
	return ok && isLinkedSession(name) && (len(rest) == len("-lys-ab12") && strings.HasPrefix(rest, "-lys-") ||
		len(rest) == len("-kero-ab12") && strings.HasPrefix(rest, "-kero-"))
}
