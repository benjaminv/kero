//go:build !windows

package daemon

import "testing"

func TestParseTmuxList(t *testing.T) {
	out := "work\t1\tclaude\t%1\t1\t1\t2.1.50\t/w\twaiting\t✳ Fix login\n" +
		"work\t1\tclaude\t%2\t0\t1\tzsh\t/w\t\t\n" + // not the window's active pane
		"work-lys-ab12\t1\tclaude\t%1\t1\t1\t2.1.50\t/w\twaiting\t✳ Fix login\n" + // a link: once
		"web\t2\tvim\t%5\t1\t0\tvim\t/site\t\tvim title\n"
	ws, marks := parseTmuxList(out)
	if len(ws) != 2 {
		t.Fatalf("windows = %+v", ws)
	}
	if w := ws[0]; w.Session != "work" || w.Agent != "claude" || w.Process != "claude" || !w.Attached || w.Title != "✳ Fix login" {
		t.Errorf("first = %+v", w)
	}
	if w := ws[1]; w.Session != "web" || w.Index != 2 || w.Agent != "" || w.Process != "vim" || w.Attached {
		t.Errorf("second = %+v", w)
	}
	if marks["%1"] != "waiting" {
		t.Errorf("marks = %v", marks)
	}
}

func TestSplitScreens(t *testing.T) {
	out := screenMark + "%1\nline a\nline b\n" + screenMark + "%2\nother\n"
	s := splitScreens(out)
	if s["%1"] != "line a\nline b\n" || s["%2"] != "other\n" {
		t.Errorf("screens = %q", s)
	}
}

func TestIsLinkedSession(t *testing.T) {
	for name, want := range map[string]bool{"cto-lys-ab12": true, "cto-kero-0507": true, "cto": false, "my-lys-app": false, "a-lys-xyz1": false} {
		if isLinkedSession(name) != want {
			t.Errorf("isLinkedSession(%q) = %v", name, !want)
		}
	}
}
