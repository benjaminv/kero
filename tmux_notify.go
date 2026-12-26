package main

import (
	"kero/internal/proto"
	"kero/locales"

	"github.com/egoist/mygo"
)

// tmuxKey names a tmux window for notifications by its host and its pane,
// which tmux keeps while the window lives, whatever it is moved or renamed to.
func tmuxKey(h *host, w proto.TmuxWindow) string {
	return h.name + "\x00" + w.Pane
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
	live := map[string]bool{}
	for _, h := range a.hosts {
		// What a lost host's windows said is old news.
		if h.remote() && h.conn != connReady {
			continue
		}
		for _, w := range h.tmux {
			if w.Status == "" {
				continue
			}
			k := tmuxKey(h, w)
			live[k] = true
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
			if first || !seen || prev == w.Status || watching {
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
			a.showTmuxNotification(h, w, k, title, body)
		}
	}
	for k := range a.tmuxStatuses {
		if !live[k] {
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
