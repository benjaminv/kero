package main

import (
	"strings"

	"kero/internal/proto"
	"kero/locales"

	"github.com/egoist/mygo"
)

// tmuxKey names a tmux window for notifications by its host and its pane,
// which tmux keeps while the window lives, whatever it is moved or renamed
// to. A pane's id (%3) has no "|", so the host is all before the last.
func tmuxKey(h *host, w proto.TmuxWindow) string {
	return h.name + "|" + w.Pane
}

// tmuxKeyHost is the host's name in a tmuxKey.
func tmuxKeyHost(k string) string {
	return k[:strings.LastIndex(k, "|")]
}

// tmuxInSessions is the tmux panes a host's own sessions show, where the
// user attached tmux by hand: the session tells of their agents already.
func (a *App) tmuxInSessions(h *host) map[string]bool {
	in := map[string]bool{}
	for i := range a.st.Sessions {
		s := &a.st.Sessions[i]
		if a.hostOf(s.ID) != h || a.tmuxHidden(h, s) {
			continue
		}
		for _, p := range s.Panes {
			if p.Tmux != "" {
				in[p.Tmux] = true
			}
		}
	}
	return in
}

// tmuxWatching reports whether the user looks at a tmux window: it is in
// the pane shown, and the window has the focus.
func (a *App) tmuxWatching(h *host, w proto.TmuxWindow) bool {
	return a.active && a.focused && a.tmuxShown(h) == w.Pane
}

// readTmux marks the tmux windows the user looks at read, and reports
// whether any was unread.
func (a *App) readTmux() bool {
	read := false
	for _, h := range a.hosts {
		for _, w := range h.tmux {
			if a.tmuxUnread[tmuxKey(h, w)] && a.tmuxWatching(h, w) {
				delete(a.tmuxUnread, tmuxKey(h, w))
				read = true
			}
		}
	}
	return read
}

// notifyTmux does for the agents in tmux windows what notify does for
// sessions: a window whose agent finished while the user was elsewhere is
// unread until they look at it, and one that needs them or failed tells
// so. It returns how many need the user, and how many are unread.
func (a *App) notifyTmux(first bool) (waiting, unread int) {
	if a.tmuxStatuses == nil {
		a.tmuxStatuses, a.tmuxUnread = map[string]proto.Status{}, map[string]bool{}
	}
	live, listed, ready := map[string]bool{}, map[string]bool{}, map[string]bool{}
	for _, h := range a.hosts {
		listed[h.name] = false
		// What a lost host's windows said is old news. Its marks stay for
		// when it is back.
		if h.remote() && h.conn != connReady {
			continue
		}
		ready[h.name] = true
		// Back, it marks what finished meanwhile unread, without a
		// notification each, as its sessions do.
		quiet := first || h.remote() && !a.tmuxReady[h.name]
		// A list that failed is empty: it tells no window went.
		listed[h.name] = len(h.tmux) > 0
		inSessions := a.tmuxInSessions(h)
		for _, w := range h.tmux {
			k := tmuxKey(h, w)
			live[k] = true
			if w.Status == "" || inSessions[w.Pane] {
				continue
			}
			prev, seen := a.tmuxStatuses[k]
			a.tmuxStatuses[k] = w.Status
			watching := a.tmuxWatching(h, w)
			if watching {
				delete(a.tmuxUnread, k)
			} else if seen && prev == proto.Working && w.Status == proto.Idle {
				a.tmuxUnread[k] = true
			}
			switch {
			case w.Status == proto.Waiting:
				waiting++
			case a.tmuxUnread[k]:
				unread++
			}
			if quiet || !seen || prev == w.Status || watching {
				continue
			}
			name := tmuxName(w)
			if h.remote() {
				name += " · " + h.name
			}
			var title, body string
			switch {
			case w.Status == proto.Waiting && a.set.NotifyWaiting:
				title, body = locales.NotifyNeedsYouTitle(name), locales.NotifyWaitingBody()
			case w.Status == proto.Failed && a.set.NotifyFailed:
				title, body = locales.NotifyFailedTitle(name), locales.NotifyFailedBody(w.Session)
			case w.Status == proto.Idle && prev == proto.Working && a.set.NotifyDone:
				title, body = locales.NotifyDoneTitle(name), locales.NotifyDoneBody(w.Agent, h.shortDir(w.Dir))
			default:
				continue
			}
			if a.set.BounceDock && (w.Status == proto.Waiting || w.Status == proto.Failed) {
				mygo.App.Dock.Bounce(false)
			}
			if a.tmuxNotice != nil {
				a.tmuxNotice(title)
				continue
			}
			a.showTmuxNotification(h, w, k, title, body)
		}
	}
	a.tmuxReady = ready
	// Forget the windows gone from a host's list, and every one of a
	// host removed.
	for k := range a.tmuxStatuses {
		host := tmuxKeyHost(k)
		if on, known := listed[host]; !known || on && !live[k] {
			delete(a.tmuxStatuses, k)
			delete(a.tmuxUnread, k)
		}
	}
	return waiting, unread
}

// showTmuxNotification shows a notification that opens the window when
// clicked, where it is then.
func (a *App) showTmuxNotification(h *host, w proto.TmuxWindow, k, title, body string) {
	if !mygo.NotificationsSupported() {
		return
	}
	n := mygo.NewNotification(mygo.NotificationOptions{ID: "tmux/" + k, Group: "tmux/" + k, Title: title, Body: body, Silent: !a.set.NotifySound})
	n.OnClick(func() {
		a.update(func() {
			for _, now := range h.tmux {
				if now.Pane == w.Pane {
					a.showTmux(h, now)
					break
				}
			}
			a.showWindow()
		})
		n.Close()
	})
	go n.Show()
}
