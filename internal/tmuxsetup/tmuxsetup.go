// Package tmuxsetup runs Lys's tmux setup (files/kero-tmux-setup) on the
// machine it runs on: tmux-resurrect and tmux-continuum, the Claude pane
// recorder, resumer and status hook, and the login agents that start tmux
// and save it. It is Lys 1.x's script, with its paths, so a machine Lys
// 1.x set up reads as set up.
package tmuxsetup

import (
	"bufio"
	"context"
	"embed"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

//go:embed all:files
var files embed.FS

// Snapshot is when files was copied from Lys 1.x's tmux folder: the time
// of its last commit there (kero 02dae4e). The extracted files carry it,
// as the script keeps an installed program newer than its own copy, and
// says when one is older: set it anew with every copy.
var Snapshot = time.Unix(1798196857, 0)

// Item is a line of the script's report: a piece, its state (ok,
// missing, needed, done, error, …) and what to say of it.
type Item struct {
	Key    string `json:"key"`
	State  string `json:"state"`
	Detail string `json:"detail,omitempty"`
}

// Options are the script's, which a caller may pass.
type Options struct {
	AllowStartServer bool   `json:"allowStartServer,omitempty"`
	UpdateSettings   bool   `json:"updateSettings,omitempty"`
	LabelPrefix      string `json:"labelPrefix,omitempty"`
	Lang             string `json:"lang,omitempty"`
	RemoteControl    string `json:"remoteControl,omitempty"` // on, off or ""
	// For tests: a tmux socket name, and no launchd or systemd.
	Socket      string `json:"socket,omitempty"`
	SkipLaunchd bool   `json:"skipLaunchd,omitempty"`
}

func (o Options) args() []string {
	var a []string
	if o.Socket != "" {
		a = append(a, "-L", o.Socket)
	}
	if o.SkipLaunchd {
		a = append(a, "--skip-launchd")
	}
	if o.AllowStartServer {
		a = append(a, "--allow-start-server")
	}
	if o.UpdateSettings {
		a = append(a, "--update-settings")
	}
	if o.LabelPrefix != "" {
		a = append(a, "--label-prefix", o.LabelPrefix)
	}
	if o.Lang != "" {
		a = append(a, "--lang", o.Lang)
	}
	if o.RemoteControl == "on" || o.RemoteControl == "off" {
		a = append(a, "--remote-control", o.RemoteControl)
	}
	return a
}

// Run runs the script: mode "status" reports and changes nothing, "apply"
// sets up what is missing. The files go in a private folder that goes
// after.
func Run(ctx context.Context, mode string, o Options, env []string) ([]Item, error) {
	if mode != "status" && mode != "apply" {
		return nil, errors.New("tmux setup: mode is status or apply")
	}
	dir, err := os.MkdirTemp("", "lys-tmux-setup-")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	if err := extract(dir); err != nil {
		return nil, err
	}
	// Cloning the plugins from GitHub on a slow host takes a while.
	ctx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	cmd := exec.CommandContext(ctx, "/bin/bash", append([]string{filepath.Join(dir, "tmux", "kero-tmux-setup"), mode}, o.args()...)...)
	cmd.Env = env
	cmd.Stdin = nil
	out, runErr := cmd.CombinedOutput()
	items := Parse(string(out))
	if runErr != nil && !hasResult(items) {
		detail := strings.TrimSpace(string(out))
		if len(detail) > 400 {
			detail = detail[len(detail)-400:]
		}
		items = append(items, Item{Key: "result", State: "error", Detail: runErr.Error() + ": " + detail})
	}
	return items, nil
}

func hasResult(items []Item) bool {
	for _, it := range items {
		if it.Key == "result" {
			return true
		}
	}
	return false
}

// Parse reads the script's report: a line an item, tab-separated.
func Parse(out string) []Item {
	var items []Item
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		f := strings.SplitN(sc.Text(), "\t", 3)
		if len(f) < 2 {
			continue
		}
		it := Item{Key: f[0], State: f[1]}
		if len(f) == 3 {
			it.Detail = f[2]
		}
		items = append(items, it)
	}
	return items
}

// extract writes the files under dir/tmux, the script and its programs
// executable.
func extract(dir string) error {
	return fs.WalkDir(files, "files", func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel := strings.TrimPrefix(strings.TrimPrefix(p, "files"), "/")
		target := filepath.Join(dir, "tmux", filepath.FromSlash(rel))
		if d.IsDir() {
			return os.MkdirAll(target, 0o700)
		}
		b, err := files.ReadFile(p)
		if err != nil {
			return err
		}
		mode := os.FileMode(0o600)
		if rel == "kero-tmux-setup" || strings.HasPrefix(rel, "bin/") {
			mode = 0o700
		}
		if err := os.WriteFile(target, b, mode); err != nil {
			return err
		}
		return os.Chtimes(target, Snapshot, Snapshot)
	})
}
