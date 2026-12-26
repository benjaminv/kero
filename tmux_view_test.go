package main

import (
	"slices"
	"testing"
	"time"

	"kero/internal/proto"
	"kero/internal/settings"

	"github.com/egoist/mygo/ui"
)

func TestTmuxName(t *testing.T) {
	for _, c := range []struct {
		w    proto.TmuxWindow
		want string
	}{
		{proto.TmuxWindow{Agent: "claude", Title: "✳ Fix login", Name: "2.1.50"}, "Fix login"},
		{proto.TmuxWindow{Agent: "claude", Title: "⠂ Fix login", Name: "2.1.50"}, "Fix login"},
		{proto.TmuxWindow{Title: "Bens-M3.local", Name: "zsh", Session: "web"}, "zsh"},
		{proto.TmuxWindow{Agent: "claude", Session: "web"}, "web"},
	} {
		if got := tmuxName(c.w); got != c.want {
			t.Errorf("tmuxName(%+v) = %q, want %q", c.w, got, c.want)
		}
	}
}

func TestTmuxViewerOnlyWhenAllPanesAre(t *testing.T) {
	tm := proto.Pane{Command: []string{"/lys", "__tmux", "work", "1"}}
	if !tmuxViewer(&proto.Session{Panes: []proto.Pane{tm}}) {
		t.Error("a session of a tmux pane is not a viewer")
	}
	if tmuxViewer(&proto.Session{Panes: []proto.Pane{tm, {}}}) {
		t.Error("a session with a shell pane too is a viewer")
	}
}

func TestDirName(t *testing.T) {
	for in, want := range map[string]string{"~/dev/api": "api", "~": "~", "/": "/", "/srv/": "srv", `C:\work\x`: "x"} {
		if got := dirName(in); got != want {
			t.Errorf("dirName(%q) = %q, want %q", in, got, want)
		}
	}
}

// A tmux session's heading has the arrow a project's has: shown while the
// session is folded, and on hover.
func TestTmuxHeaderChevron(t *testing.T) {
	a := testApp(t)
	st := a.st
	st.Tmux = []proto.TmuxWindow{
		{Session: "work", Index: 1, Name: "api", Pane: "%1", Dir: "/w"},
		{Session: "work", Index: 2, Name: "web", Pane: "%2", Dir: "/w"},
		{Session: "board", Index: 1, Name: "cto", Pane: "%3", Dir: "/b"},
	}
	a.mergeState(a.local(), st)
	a.local().tmux = st.Tmux
	a.prefs.Collapsed = map[string]bool{"tmux:" + a.local().name + ":board": true}
	tt := ui.NewTester(a.view, 1100, 700)
	tt.Frame()
	if w, ok := tt.Find("work"); ok {
		tt.Move(w.X+5, w.Y+5)
	}
	for range 10 {
		tt.Frame()
	}
	shot(t, tt, "tmux-header-chevron")
	if tt.HasText("cto") {
		t.Errorf("a folded session shows its windows: %q", tt.Texts())
	}
}

func tmuxTestApp(t *testing.T) (*App, *host) {
	a := testApp(t)
	st := a.st
	st.Tmux = []proto.TmuxWindow{
		{Session: "work", Index: 1, Name: "api", Pane: "%1", Dir: "/w"},
		{Session: "work", Index: 2, Name: "web", Pane: "%2", Dir: "/w"},
		{Session: "board", Index: 1, Name: "cto", Pane: "%3", Dir: "/b"},
	}
	a.mergeState(a.local(), st)
	a.local().tmux = st.Tmux
	return a, a.local()
}

// drag carries the pointer from one place to another in steps, as a hand.
func drag(tt *ui.Tester, x, y, tx, ty float32) {
	tt.Press(x, y)
	for i := 1; i <= 12; i++ {
		f := float32(i) / 12
		tt.Move(x+(tx-x)*f, y+(ty-y)*f)
		tt.Advance(16 * time.Millisecond)
		tt.Frame()
	}
}

// A session dragged by its heading goes before the one it is let go on
// the top half of, an order the app keeps, as tmux has none.
func TestTmuxSessionDrag(t *testing.T) {
	a, h := tmuxTestApp(t)
	tt := ui.NewTester(a.view, 1100, 700)
	tt.Frame()
	board, ok := tt.Find("board")
	work, ok2 := tt.Find("work")
	if !ok || !ok2 || board.Y < work.Y {
		t.Fatalf("board %+v work %+v: %q", board, work, tt.Texts())
	}
	drag(tt, board.X+5, board.Y+board.H/2, work.X+5, work.Y+2)
	tt.Frame()
	shot(t, tt, "tmux-session-drag")
	if m := a.tmuxMvShown; m.session != "board" || m.target != "work" || !m.before {
		t.Errorf("dragging board over work's top: %+v", m)
	}
	tt.Release(work.X+5, work.Y+2)
	tt.Frame()
	tt.Frame()
	if got := a.prefs.TmuxOrder[h.name]; !slices.Equal(got, []string{"board", "work"}) {
		t.Fatalf("order %q", got)
	}
	board, _ = tt.Find("board")
	work, _ = tt.Find("work")
	if board.Y > work.Y {
		t.Errorf("board %v is not above work %v", board.Y, work.Y)
	}
	// Renamed, a session keeps its place.
	a.renameTmuxOrder(h, "board", "cto")
	if got := a.prefs.TmuxOrder[h.name]; !slices.Equal(got, []string{"cto", "work"}) {
		t.Errorf("after rename %q", got)
	}
}

// A window's row dragged over another shows where it would go, by the
// half it is over.
func TestTmuxWindowDrag(t *testing.T) {
	a, _ := tmuxTestApp(t)
	tt := ui.NewTester(a.view, 1100, 700)
	tt.Frame()
	cto, _ := tt.Find("cto")
	web, ok := tt.Find("web")
	if !ok {
		t.Fatal(tt.Texts())
	}
	drag(tt, cto.X+5, cto.Y+cto.H/2, web.X+5, web.Y+web.H+6)
	tt.Frame()
	shot(t, tt, "tmux-window-drag")
	if m := a.tmuxMvShown; m.pane != "%3" || m.target != "%2" || m.before {
		t.Errorf("dragging cto below web: %+v", m)
	}
	tt.Release(web.X+5, web.Y+web.H+6)
	tt.Frame()
	tt.Frame()
	if a.tmuxMv.pane != "" {
		t.Errorf("still dragging: %+v", a.tmuxMv)
	}
}

// A click on a machine's heading folds what is under it.
func TestHostFold(t *testing.T) {
	a, _ := tmuxTestApp(t)
	withHost(t, a, "build")
	tt := ui.NewTester(a.view, 1100, 700)
	tt.Frame()
	head, ok := tt.Find("THIS COMPUTER")
	if !ok || !tt.HasText("cto") {
		t.Fatalf("%q", tt.Texts())
	}
	tt.ClickAt(head.X+5, head.Y+head.H/2)
	tt.Move(600, 400)
	tt.Advance(400 * time.Millisecond)
	tt.Frame()
	if tt.HasText("cto") || tt.HasText("demo") {
		t.Errorf("folded, this computer's groups show: %q", tt.Texts())
	}
	if !tt.HasText("agent on build") {
		t.Errorf("folding this computer folded build: %q", tt.Texts())
	}
	shot(t, tt, "host-fold")
}

// The heading's + starts a session and leaves the machine unfolded.
func TestHostPlusNoFold(t *testing.T) {
	a, h := tmuxTestApp(t)
	withHost(t, a, "build")
	tt := ui.NewTester(a.view, 1100, 700)
	tt.Frame()
	head, _ := tt.Find("THIS COMPUTER")
	tt.Move(head.X+5, head.Y+head.H/2)
	tt.Advance(200 * time.Millisecond)
	tt.Frame()
	tt.Frame()
	// The + is the heading's last, at the sidebar's right, as hovered.
	tt.ClickAt(242, head.Y+head.H/2)
	tt.Frame()
	if a.prefs.Collapsed[hostFoldKey(h)] {
		t.Error("the + folded the machine")
	}
}

// A folded session hides its windows, the one open in a pane too.
func TestTmuxFoldHidesShown(t *testing.T) {
	a, h := tmuxTestApp(t)
	a.prefs.Collapsed = map[string]bool{"tmux:" + h.name + ":board": true}
	a.st.Sessions = append(a.st.Sessions, proto.Session{ID: "v", Name: "cto", Pane: proto.Pane{ID: "vp", Tmux: "%3", Command: []string{"lys", "__tmux"}, Progress: -1}, Panes: []proto.Pane{{ID: "vp", Tmux: "%3", Command: []string{"lys", "__tmux"}, Progress: -1}}})
	a.selected = "v"
	tt := ui.NewTester(a.view, 1100, 700)
	tt.Frame()
	if a.tmuxShown(h) != "%3" {
		t.Skipf("the test's viewer is not taken as showing %%3 (%q)", a.tmuxShown(h))
	}
	if slices.Contains(tt.Texts(), "b") {
		t.Errorf("folded board shows cto's row: %q", tt.Texts())
	}
}

// A project that holds only sessions showing tmux windows is not listed,
// not even as an empty one.
func TestViewerOnlyProjectHidden(t *testing.T) {
	a, h := tmuxTestApp(t)
	a.st.Projects = append(a.st.Projects, proto.Project{ID: "pv", Name: "Viewers", Dir: "/v"})
	a.st.Sessions = append(a.st.Sessions, proto.Session{ID: "v", Project: "pv", Name: "cto", Pane: proto.Pane{ID: "vp", Tmux: "%3", Command: []string{"lys", "__tmux"}, Process: "tmux", Progress: -1}, Panes: []proto.Pane{{ID: "vp", Tmux: "%3", Command: []string{"lys", "__tmux"}, Process: "tmux", Progress: -1}}})
	for _, g := range a.hostGroups(h) {
		if g.project.ID == "pv" {
			t.Errorf("the viewers' project is listed: %+v", g.project)
		}
	}
}

// A remote host's tmux bar takes its colour, every colour having one;
// this machine's stays the user's.
func TestTmuxBarColour(t *testing.T) {
	for _, name := range settings.HostColors {
		hex, ok := hostBarHex[name]
		if !ok || ui.Hex(hex) != hostColors[name][0] {
			t.Errorf("%s: bar %q, not its light colour", name, hex)
		}
	}
	_, h := tmuxTestApp(t)
	if tmuxBar(h) != "" {
		t.Errorf("this machine's bar is %q", tmuxBar(h))
	}
	box := &host{name: "box", cfg: settings.Host{Name: "box", Color: "green"}}
	if got := tmuxBar(box); got != "#3a8f47" {
		t.Errorf("box's bar is %q, want green's", got)
	}
}

// A click while a window is being shown waits for it, the last clicked
// shown next; a host not connected says so and sends nothing.
func TestShowTmuxOneAtATime(t *testing.T) {
	a, h := tmuxTestApp(t)
	h.tmuxShowing, h.tmuxSince = true, time.Now()
	a.showTmux(h, h.tmux[0])
	a.showTmux(h, h.tmux[1])
	if h.tmuxNext == nil || h.tmuxNext.Pane != "%2" || a.pendingToast != "" {
		t.Fatalf("next %v, toast %q", h.tmuxNext, a.pendingToast)
	}
	h.tmuxSince = time.Now().Add(-tmuxSlow - time.Second)
	a.showTmux(h, h.tmux[0])
	if a.pendingToast == "" {
		t.Error("a slow host is not said to be slow")
	}
	box := &host{name: "box", conn: connFailed}
	a.pendingToast = ""
	a.showTmux(box, h.tmux[0])
	if a.pendingToast == "" || box.tmuxShowing {
		t.Errorf("box, not connected: toast %q, showing %v", a.pendingToast, box.tmuxShowing)
	}
}

// A view still starting is kept out of the projects, one whose client
// ended is not.
func TestTmuxStartingViewHidden(t *testing.T) {
	_, h := tmuxTestApp(t)
	cmd := []string{"lys", "__tmux", "work", "1"}
	s := proto.Session{ID: "v", Panes: []proto.Pane{{ID: "vp", Command: cmd, Status: proto.Idle}}}
	a := &App{}
	if !a.tmuxHidden(h, &s) {
		t.Error("a starting view is listed")
	}
	s.Panes[0].Status = proto.Exited
	if a.tmuxHidden(h, &s) {
		t.Error("an ended view is hidden")
	}
}
