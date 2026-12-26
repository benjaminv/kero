package daemon

import (
	"context"
	"net"
	"os"
	"os/exec"
	"path/filepath"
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
	killOrphanForwards()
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
		if f.Local && portTaken(f.Port) {
			say("busy", "")
			if !sleepCtx(ctx, 10*time.Second) {
				return
			}
			continue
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

// forwardArgs begin every forward's ssh, which is how killOrphanForwards
// knows one of them from the user's own ssh.
const forwardArgs = "-N -T -o ExitOnForwardFailure=yes -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ServerAliveCountMax=3"

// runForward runs ssh for a forward until it ends, calling open once it
// has held a few seconds, and returns what ssh last said.
func runForward(ctx context.Context, f settings.Forward, open func()) string {
	flag, spec := f.SSHSpec()
	args := append(strings.Fields(forwardArgs), flag, spec)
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
	ownGroup(cmd)
	stderr := &tailWriter{n: 4096}
	cmd.Stderr = stderr
	if err := cmd.Start(); err != nil {
		return err.Error()
	}
	noteForwardPID(cmd.Process.Pid, true)
	defer noteForwardPID(cmd.Process.Pid, false)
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

// portTaken reports whether a program here listens on a port: one that
// takes a connection, on any address, as SO_REUSEADDR lets a bind of
// 127.0.0.1 succeed beside a listener on all addresses.
func portTaken(port int) bool {
	c, err := net.DialTimeout("tcp", "127.0.0.1:"+strconv.Itoa(port), 300*time.Millisecond)
	if err == nil {
		c.Close()
		return true
	}
	ln, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port))
	if err != nil {
		return true
	}
	ln.Close()
	return false
}

// The ssh of each forward is noted in a file, for the next kerod to end
// one this kerod left when it died without stopping it, which would hold
// its port.
var forwardPIDs = struct {
	sync.Mutex
	m       map[int]bool
	stopped bool
}{m: map[int]bool{}}

// stopForwards ends every forward's ssh as kerod exits, before the
// process can end without its goroutines, and clears the file.
func stopForwards() {
	forwardPIDs.Lock()
	defer forwardPIDs.Unlock()
	forwardPIDs.stopped = true
	for pid := range forwardPIDs.m {
		killForward(pid)
	}
	os.Remove(forwardPIDFile())
}

func forwardPIDFile() string { return filepath.Join(proto.Dir(), "forwards.pid") }

func noteForwardPID(pid int, on bool) {
	forwardPIDs.Lock()
	defer forwardPIDs.Unlock()
	if forwardPIDs.stopped {
		if on {
			killForward(pid)
		}
		return
	}
	if on {
		forwardPIDs.m[pid] = true
	} else {
		delete(forwardPIDs.m, pid)
	}
	if len(forwardPIDs.m) == 0 {
		os.Remove(forwardPIDFile())
		return
	}
	var b strings.Builder
	for p := range forwardPIDs.m {
		b.WriteString(strconv.Itoa(p) + "\n")
	}
	os.WriteFile(forwardPIDFile(), []byte(b.String()), 0o600)
}

// killOrphanForwards ends the ssh of forwards a kerod before left: those
// noted that are orphans running a forward's ssh, as a noted pid may since
// be another program's, after a reboot.
func killOrphanForwards() {
	b, err := os.ReadFile(forwardPIDFile())
	if err != nil {
		return
	}
	for _, l := range strings.Fields(string(b)) {
		if pid, err := strconv.Atoi(l); err == nil && pid > 1 && isOrphanForward(pid) {
			killForward(pid)
		}
	}
	os.Remove(forwardPIDFile())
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

// tailWriter keeps the last n bytes written, where ssh says why it ended.
type tailWriter struct {
	mu  sync.Mutex
	buf []byte
	n   int
}

func (t *tailWriter) Write(p []byte) (int, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.buf = append(t.buf, p...)
	if len(t.buf) > t.n {
		t.buf = append([]byte(nil), t.buf[len(t.buf)-t.n:]...)
	}
	return len(p), nil
}

func (t *tailWriter) String() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	return string(t.buf)
}
