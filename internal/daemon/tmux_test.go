//go:build !windows

package daemon

import (
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"kero/internal/proto"
)

func TestTmuxSocket(t *testing.T) {
	for _, c := range []struct {
		args []string
		want []string
	}{
		{[]string{"tmux", "attach"}, nil},
		{[]string{"tmux", "-L", "work", "new-session", "-A", "-s", "x", "-L", "no"}, []string{"-L", "work"}},
		{[]string{"tmux", "-u", "-Sfoo/sock", "attach"}, []string{"-S", "foo/sock"}},
		{[]string{"tmux", "-2", "-S", "/tmp/s", "-L", "b"}, []string{"-S", "/tmp/s", "-L", "b"}},
		{[]string{"tmux", "-f", "/home/x/.tmux.conf", "-L", "work", "attach"}, []string{"-L", "work"}},
	} {
		if got := tmuxSocket(c.args); !slices.Equal(got, c.want) {
			t.Errorf("tmuxSocket(%q) = %q, want %q", c.args, got, c.want)
		}
	}
}

func TestPanePathPutsLysFirstAndDropsAppBundles(t *testing.T) {
	dir := t.TempDir()
	lys1 := filepath.Join(dir, "Lys.app", "Contents", "MacOS")
	other := filepath.Join(dir, "Other.app", "Contents", "MacOS")
	os.MkdirAll(lys1, 0o755)
	os.MkdirAll(other, 0o755)
	os.WriteFile(filepath.Join(lys1, "lys"), nil, 0o755)
	// As a Lys 1.x pane sets it: its bundle first. Another app's bundle,
	// with no lys or kero in it, stays.
	in := lys1 + ":" + other + ":/opt/homebrew/bin:/usr/bin:/lys/bin"
	if got, want := panePath(in, "/lys/bin"), "/lys/bin:"+other+":/opt/homebrew/bin:/usr/bin"; got != want {
		t.Errorf("panePath = %q, want %q", got, want)
	}
}

// Under launchd, kerod's PATH is the system's alone: Homebrew's tmux is
// still found.
func TestTmuxBinaryWithAServicePath(t *testing.T) {
	t.Setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
	want := ""
	for _, p := range []string{"/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"} {
		if _, err := os.Stat(p); err == nil {
			want = p
			break
		}
	}
	if want == "" {
		t.Skip("no tmux here")
	}
	if got := tmuxBinary(0, []string{"tmux"}); got == "" {
		t.Errorf("tmuxBinary found no tmux, want one such as %s", want)
	}
}

// A pane showing a window keeps the host's bar colour for a restore.
func TestTmuxCommandBar(t *testing.T) {
	d := &Daemon{exe: "lys"}
	cmd := strings.Join(d.tmuxCommand(proto.TmuxShowParams{Session: "Dc", Index: 2, Bar: "#3a8f47"}), " ")
	if !strings.Contains(cmd, "__tmux") || !strings.Contains(cmd, "--bar #3a8f47 Dc 2") {
		t.Errorf("command %q", cmd)
	}
	cmd = strings.Join(d.tmuxCommand(proto.TmuxShowParams{Session: "Dc", Index: 2, Bar: "x;y"}), " ")
	if strings.Contains(cmd, "--bar") {
		t.Errorf("a bar that is no colour: %q", cmd)
	}
}

// A view tmux.show started that is no client gives way; one that is, and
// any session of the user's, stay.
func TestIdleTmuxViews(t *testing.T) {
	view := []string{"lys", "__tmux", "Dc", "1"}
	old := time.Now().Add(-time.Minute).UnixMilli()
	attached := &pane{info: proto.Pane{ID: "b", Command: view}}
	attached.tmux.at = time.Now()
	d := &Daemon{sessions: []*session{
		{id: "idle", panes: []*pane{{info: proto.Pane{ID: "a", Command: view, Created: old}}}},
		{id: "new", panes: []*pane{{info: proto.Pane{ID: "f", Command: view, Created: time.Now().UnixMilli()}}}},
		{id: "shown", panes: []*pane{attached}},
		{id: "shell", panes: []*pane{{info: proto.Pane{ID: "c"}}}},
		{id: "mixed", panes: []*pane{{info: proto.Pane{ID: "d", Command: view}}, {info: proto.Pane{ID: "e"}}}},
	}}
	if got := d.idleTmuxViews(""); !slices.Equal(got, []string{"idle"}) {
		t.Errorf("idle views %q, want only idle", got)
	}
	// The app's own view gives way however new.
	if got := d.idleTmuxViews("new"); !slices.Equal(got, []string{"idle", "new"}) {
		t.Errorf("idle views %q, want idle and new", got)
	}
}
