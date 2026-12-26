package shell

import "testing"

func TestTmuxBar(t *testing.T) {
	for c, want := range map[string]string{
		"#3a8f47":          "bg=#3a8f47,fg=#ffffff",
		"":                 "",
		"3a8f47":           "",
		"#3a8f4":           "",
		"#zzzzzz":          "",
		"#3a8f47,fg=black": "",
	} {
		if got := TmuxBar(c); got != want {
			t.Errorf("TmuxBar(%q) = %q, want %q", c, got, want)
		}
	}
}
