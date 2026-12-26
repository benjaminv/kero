//go:build !windows

package clilink

import (
	"os"
	"path/filepath"

	"kero/internal/proto"
)

func target(bin string) string {
	t, _ := os.Readlink(filepath.Join(bin, proto.Command))
	return t
}

func link(exe, bin string) error {
	os.MkdirAll(bin, 0o755)
	link := filepath.Join(bin, proto.Command)
	if filepath.Clean(exe) == link {
		return nil // the link itself, which would then point at itself
	}
	if cur, err := os.Readlink(link); err == nil && cur == exe {
		return nil
	}
	os.Remove(link)
	return os.Symlink(exe, link)
}
