package main

import (
	"testing"

	"kero/internal/proto"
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
