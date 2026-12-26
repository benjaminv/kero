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
	if _, ok := a.tmuxStatuses["|%1"]; ok || len(a.tmuxStatuses) != 2 {
		t.Fatalf("statuses %v", a.tmuxStatuses)
	}
}

// A window shown in a session of the user's, where they attached tmux by
// hand, is that session's to tell of: counted once.
func TestTmuxInSessionCountsOnce(t *testing.T) {
	a, h := tmuxTestApp(t)
	a.set.NotifyDone, a.set.NotifyWaiting = false, false
	a.st.Sessions = append(a.st.Sessions, proto.Session{ID: "own", Name: "shell", Pane: proto.Pane{ID: "op", Tmux: "%2", Progress: -1}, Panes: []proto.Pane{{ID: "op", Tmux: "%2", Progress: -1}}})
	a.mergeState(h, a.st)
	h.tmux[1].Status = proto.Waiting
	if w, _ := a.notifyTmux(true); w != 0 {
		t.Errorf("waiting %d: the session counts web already", w)
	}
}

// A lost host keeps its windows' unread marks, and a list that failed
// forgets none.
func TestTmuxUnreadKept(t *testing.T) {
	a, h := tmuxTestApp(t)
	a.set.NotifyDone, a.set.NotifyWaiting = false, false
	h.tmux[0].Status = proto.Working
	a.notifyTmux(true)
	h.tmux[0].Status = proto.Idle
	a.notifyTmux(false)
	k := tmuxKey(h, h.tmux[0])
	if !a.tmuxUnread[k] {
		t.Fatal("api is not unread")
	}
	ws := h.tmux
	h.tmux = nil
	a.notifyTmux(false)
	if !a.tmuxUnread[k] {
		t.Fatal("an empty list forgot api's mark")
	}
	h.tmux = ws
	box := &host{name: "box"}
	a.hosts = append(a.hosts, box)
	a.tmuxUnread["box|%9"], a.tmuxStatuses["box|%9"] = true, proto.Idle
	a.notifyTmux(false)
	if !a.tmuxUnread["box|%9"] {
		t.Fatal("box, not connected, lost its mark")
	}
	a.hosts = a.hosts[:len(a.hosts)-1]
	a.notifyTmux(false)
	if _, ok := a.tmuxStatuses["box|%9"]; ok {
		t.Fatal("box, removed, is remembered")
	}
}

// A host back from a lost connection marks what finished meanwhile
// unread, quietly, and notifies again after.
func TestTmuxReconnectQuiet(t *testing.T) {
	a, _ := tmuxTestApp(t)
	a.set.NotifyDone, a.set.BounceDock = true, false
	var told []string
	a.tmuxNotice = func(title string) { told = append(told, title) }
	box := &host{name: "box", conn: connReady, tmux: []proto.TmuxWindow{{Session: "s", Index: 1, Pane: "%1", Status: proto.Working, Agent: "claude"}}}
	a.hosts = append(a.hosts, box)
	a.notifyTmux(true)
	if !a.tmuxReady["box"] {
		t.Fatal("box, connected, is not ready")
	}
	box.conn = connFailed
	a.notifyTmux(false)
	if a.tmuxReady["box"] {
		t.Fatal("box, lost, is ready")
	}
	box.conn, box.tmux[0].Status = connReady, proto.Idle
	a.notifyTmux(false)
	if !a.tmuxUnread["box|%1"] || !a.tmuxReady["box"] || len(told) != 0 {
		t.Fatalf("unread %v, ready %v, told %q", a.tmuxUnread, a.tmuxReady, told)
	}
	// Connected, a finish notifies.
	box.tmux[0].Status = proto.Working
	a.notifyTmux(false)
	box.tmux[0].Status = proto.Idle
	a.notifyTmux(false)
	if len(told) != 1 {
		t.Fatalf("told %q, want one", told)
	}
}
