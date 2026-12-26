package main

import (
	"testing"

	"kero/internal/proto"
)

// A tmux window whose agent finishes while the user looks elsewhere is
// unread, and counted, until they show it; one that needs them counts too.
func TestTmuxUnread(t *testing.T) {
	a, h := tmuxTestApp(t)
	a.set.NotifyDone, a.set.NotifyWaiting = false, false
	set := func(st ...proto.Status) {
		for i := range h.tmux {
			h.tmux[i].Status, h.tmux[i].Agent = st[i], "claude"
		}
	}
	set(proto.Working, proto.Working, proto.Idle)
	a.notifyTmux(true)
	set(proto.Idle, proto.Waiting, proto.Idle)
	if w, u := a.notifyTmux(false); w != 1 || u != 1 {
		t.Fatalf("waiting %d, unread %d: want 1 and 1", w, u)
	}
	if !a.tmuxUnread[tmuxKey(h, h.tmux[0])] {
		t.Fatal("api, finished unseen, is not unread")
	}
	// Shown in the focused window, it is read.
	a.st.Sessions = append(a.st.Sessions, proto.Session{ID: "v", Name: "api", Pane: proto.Pane{ID: "vp", Tmux: "%1", Command: []string{"lys", "__tmux"}, Progress: -1}, Panes: []proto.Pane{{ID: "vp", Tmux: "%1", Command: []string{"lys", "__tmux"}, Progress: -1}}})
	a.mergeState(h, a.st)
	a.selected, a.active, a.focused = "v", true, true
	a.readTmux()
	if a.tmuxUnread[tmuxKey(h, h.tmux[0])] {
		t.Fatal("api, shown, is still unread")
	}
	// One that finishes while shown never is.
	set(proto.Working, proto.Waiting, proto.Idle)
	a.notifyTmux(false)
	set(proto.Idle, proto.Waiting, proto.Idle)
	if _, u := a.notifyTmux(false); u != 0 {
		t.Fatalf("unread %d after finishing while shown", u)
	}
	// A window gone is forgotten.
	h.tmux = h.tmux[1:]
	a.notifyTmux(false)
	if _, ok := a.tmuxStatuses[":%1"]; ok || len(a.tmuxStatuses) != 2 {
		t.Fatalf("statuses %v", a.tmuxStatuses)
	}
}
