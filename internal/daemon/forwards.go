package daemon

import (
	"bytes"
	"context"
	"net"
	"os/exec"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"

	"kero/internal/proto"
	"kero/internal/remote"
	"kero/internal/settings"
)

// forwardLoop keeps the configuration's port forwards open, an ssh each,
// as the configuration changes: one that ends starts again, later each
// time it fails, as after sleep or a dropped network.
func (d *Daemon) forwardLoop() {
	runs := map[string]context.CancelFunc{}
	var mu sync.Mutex
	status := map[string]proto.ForwardState{}
	publish := func() {
		mu.Lock()
		var out []proto.ForwardState
		for _, f := range settings.Load().Forwards {
			if s, ok := status[f.Line()]; ok && !f.Off {
				out = append(out, s)
			}
		}
		mu.Unlock()
		d.mu.Lock()
		same := slices.Equal(out, d.forwards)
		d.forwards = out
		d.mu.Unlock()
		if !same {
			d.changed()
		}
	}
	set := func(line, state, detail string) {
		mu.Lock()
		status[line] = proto.ForwardState{Line: line, State: state, Detail: detail}
		mu.Unlock()
		publish()
	}
	t := time.NewTicker(2 * time.Second)
	defer t.Stop()
	for {
		want := map[string]settings.Forward{}
		for _, f := range settings.Load().Forwards {
			if !f.Off {
				want[f.Line()] = f
			}
		}
		for line, cancel := range runs {
			if _, ok := want[line]; !ok {
				cancel()
				delete(runs, line)
				mu.Lock()
				delete(status, line)
				mu.Unlock()
				publish()
			}
		}
		for line, f := range want {
			if _, ok := runs[line]; !ok {
				ctx, cancel := context.WithCancel(context.Background())
				runs[line] = cancel
				go d.keepForward(ctx, f, func(state, detail string) { set(line, state, detail) })
			}
		}
		select {
		case <-d.quit:
			for _, cancel := range runs {
				cancel()
			}
			return
		case <-t.C:
		}
	}
}

// keepForward runs a forward's ssh until ctx ends, again as it ends.
func (d *Daemon) keepForward(ctx context.Context, f settings.Forward, say func(state, detail string)) {
	wait := 2 * time.Second
	for ctx.Err() == nil {
		// A port of this machine another program holds: ssh would fail
		// on it at once, so it waits for the port, as while Lys 1.x
		// still keeps the same forward.
		if f.Local {
			if ln, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(f.Port)); err != nil {
				say("busy", "")
				if !sleepCtx(ctx, 10*time.Second) {
					return
				}
				continue
			} else {
				ln.Close()
			}
		}
		say("connecting", "")
		started := time.Now()
		detail := runForward(ctx, f, func() { say("open", "") })
		if ctx.Err() != nil {
			return
		}
		if time.Since(started) > time.Minute {
			wait = 2 * time.Second
		}
		say("failed", detail)
		d.log.Printf("forward %s: %s", f.Name, detail)
		if !sleepCtx(ctx, wait) {
			return
		}
		wait = min(wait*2, time.Minute)
	}
}

// runForward runs ssh for a forward until it ends, calling open once it
// has held a few seconds, and returns what ssh last said.
func runForward(ctx context.Context, f settings.Forward, open func()) string {
	flag, spec := f.SSHSpec()
	args := []string{"-N", "-T",
		"-o", "ExitOnForwardFailure=yes", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
		"-o", "ServerAliveInterval=15", "-o", "ServerAliveCountMax=3",
		flag, spec}
	host := f.Host
	if a, err := remote.ParseAddr(f.Host); err == nil && a.Scheme == "ssh" {
		host = a.Host
		if a.Port != "" {
			args = append(args, "-p", a.Port)
		}
		if a.User != "" {
			args = append(args, "-l", a.User)
		}
	}
	cmd := exec.CommandContext(ctx, remote.SSHCommand(), append(args, "--", host)...)
	cmd.Env = remote.SSHEnv()
	var stderr bytes.Buffer
	cmd.Stderr = &limitWriter{w: &stderr, n: 4096}
	if err := cmd.Start(); err != nil {
		return err.Error()
	}
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	select {
	case err := <-done:
		return lastLine(stderr.String(), err)
	case <-time.After(4 * time.Second):
		open()
	}
	err := <-done
	return lastLine(stderr.String(), err)
}

func lastLine(out string, err error) string {
	lines := strings.Split(strings.TrimSpace(out), "\n")
	if l := strings.TrimSpace(lines[len(lines)-1]); l != "" {
		return l
	}
	if err != nil {
		return err.Error()
	}
	return "ssh ended"
}

func sleepCtx(ctx context.Context, d time.Duration) bool {
	select {
	case <-ctx.Done():
		return false
	case <-time.After(d):
		return true
	}
}

// limitWriter keeps the first n bytes written.
type limitWriter struct {
	w *bytes.Buffer
	n int
}

func (l *limitWriter) Write(p []byte) (int, error) {
	if room := l.n - l.w.Len(); room > 0 {
		l.w.Write(p[:min(room, len(p))])
	}
	return len(p), nil
}
