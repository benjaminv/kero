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
