package main

import (
	"testing"

	"kero/internal/proto"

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
