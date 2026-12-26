package tmuxsetup

import (
	"os"
	"path/filepath"
	"testing"
)

func TestParse(t *testing.T) {
	items := Parse("tools\tok\ttmux 3.4\nhook\tmissing\nnoise\n")
	if len(items) != 2 || items[0].Detail != "tmux 3.4" || items[1].State != "missing" {
		t.Errorf("Parse = %+v", items)
	}
}

func TestExtract(t *testing.T) {
	dir := t.TempDir()
	if err := extract(dir); err != nil {
		t.Fatal(err)
	}
	st, err := os.Stat(filepath.Join(dir, "tmux", "kero-tmux-setup"))
	if err != nil || st.Mode()&0o100 == 0 {
		t.Fatalf("script: %v %v", st, err)
	}
	if _, err := os.Stat(filepath.Join(dir, "tmux", "bin", "claude-agent-state")); err != nil {
		t.Error(err)
	}
}
