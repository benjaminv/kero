package main

import (
	"slices"

	"github.com/egoist/mygo/ui"

	"kero/internal/proto"
)

// A tmux window's row drags to another place among the host's windows,
// before or after the row it is let go on, or onto a session's heading,
// to that session's end: tmux moves it (tmux.window place, move). A
// session's heading drags among the host's sessions, an order the app
// keeps, as tmux keeps none.

// tmuxWinDrag is a tmux window dragged by its row.
type tmuxWinDrag struct {
	host    *host
	pane    string
	session string
}

// tmuxSesDrag is a tmux session dragged by its heading.
type tmuxSesDrag struct {
	host    *host
	session string
}

// tmuxMove is what of tmux is dragged, a window's pane or a session, and
// where it would go if let go: before or after the window of the pane, or
// the session, target ("" for nowhere new).
type tmuxMove struct {
	host    *host
	pane    string
	session string
	target  string
	before  bool
}

// tmuxGroupsOf splits a host's windows into their sessions, in the order
// the user gave them, those not in it after, in tmux's.
func (a *App) tmuxGroupsOf(h *host) [][]proto.TmuxWindow {
	var gs [][]proto.TmuxWindow
	for i := 0; i < len(h.tmux); {
		j := i
		for j < len(h.tmux) && h.tmux[j].Session == h.tmux[i].Session {
			j++
		}
		gs = append(gs, h.tmux[i:j])
		i = j
	}
	order := a.prefs.TmuxOrder[h.name]
	rank := func(s string) int {
		if i := slices.Index(order, s); i >= 0 {
			return i
		}
		return len(order)
	}
	slices.SortStableFunc(gs, func(x, y []proto.TmuxWindow) int { return rank(x[0].Session) - rank(y[0].Session) })
	return gs
}

// moveTmuxSession puts a session before or after another in the host's
// order of sessions.
func (a *App) moveTmuxSession(h *host, session, target string, before bool) {
	var order []string
	for _, g := range a.tmuxGroupsOf(h) {
		if s := g[0].Session; s != session {
			order = append(order, s)
		}
	}
	at := slices.Index(order, target)
	if at < 0 {
		return
	}
	if !before {
		at++
	}
	order = slices.Insert(order, at, session)
	if a.prefs.TmuxOrder == nil {
		a.prefs.TmuxOrder = map[string][]string{}
	}
	a.prefs.TmuxOrder[h.name] = order
	a.savePrefs()
}

// renameTmuxOrder keeps a renamed session's place in the host's order.
func (a *App) renameTmuxOrder(h *host, from, to string) {
	if i := slices.Index(a.prefs.TmuxOrder[h.name], from); i >= 0 {
		a.prefs.TmuxOrder[h.name][i] = to
		a.savePrefs()
	}
}

// dropTmuxOrder takes a killed session out of the host's order, so that a
// new one of its name does not take its place.
func (a *App) dropTmuxOrder(h *host, session string) {
	order := a.prefs.TmuxOrder[h.name]
	if i := slices.Index(order, session); i >= 0 {
		a.prefs.TmuxOrder[h.name] = slices.Delete(order, i, i+1)
		a.savePrefs()
	}
}

// placeTmuxWindow moves the window of pane before or after the window of
// target, following it on screen as tmux moves the client showing it.
func (a *App) placeTmuxWindow(h *host, pane, target string, before bool) {
	onScreen := a.tmuxShown(h) == pane
	to := ""
	for _, w := range h.tmux {
		if w.Pane == target {
			to = w.Session
		}
	}
	a.callOn(h, "tmux.window", proto.TmuxWindowParams{Pane: pane, Action: "place", Target: target, Before: before}, func(err error) {
		if err != nil {
			a.toast(err.Error())
			return
		}
		if onScreen && to != "" {
			a.tmuxFollow = h.name + "\x00" + pane + "\x00" + to
		}
	})
}

// moveTmuxWindow moves the window of pane to the end of a session.
func (a *App) moveTmuxWindow(h *host, pane, session string) {
	onScreen := a.tmuxShown(h) == pane
	a.callOn(h, "tmux.window", proto.TmuxWindowParams{Pane: pane, Action: "move", Name: session}, func(err error) {
		if err != nil {
			a.toast(err.Error())
			return
		}
		// tmux moves the client that showed it to another window: it
		// follows the window.
		if onScreen {
			a.tmuxFollow = h.name + "\x00" + pane + "\x00" + session
		}
	})
}

// overHalf reports whether the pointer over e is in its top half, and
// whether it is over e at all.
func overHalf(e ui.Element) (top, in bool) {
	_, y, in := e.PointerPosition()
	return y < e.Bounds().H/2, in
}

// tmuxLine is the line that shows where a dragged window or session goes:
// at the top of e, or its bottom.
func tmuxLine(c *ui.Context, pal *palette, top bool) {
	l := ui.Box(c.Key("tmux-insertion")).Absolute().Left(4).Right(4).Height(2).Radius(1).PassThrough().Background(pal.accent)
	if top {
		l.Top(-2)
	} else {
		l.Bottom(-2)
	}
}
