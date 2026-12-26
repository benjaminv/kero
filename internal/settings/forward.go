package settings

import (
	"fmt"
	"net"
	"strconv"
	"strings"
)

// Forward is a port forward kerod keeps open over ssh to Host (an ssh
// destination: an alias of ~/.ssh/config, [user@]host). Local listens on
// this machine's Port and reaches Target from Host; else Host listens on
// Port and reaches Target from this machine. Off keeps it saved, closed.
type Forward struct {
	Name   string `json:"name"`
	Host   string `json:"host"`
	Local  bool   `json:"local"`
	Port   int    `json:"port"`
	Target string `json:"target"` // host:port
	Off    bool   `json:"off,omitempty"`
}

// Line is the forward as the configuration's forward key writes it:
// name=host local|remote port target-host:port [off].
func (f Forward) Line() string {
	dir := "remote"
	if f.Local {
		dir = "local"
	}
	s := f.Name + "=" + f.Host + " " + dir + " " + strconv.Itoa(f.Port) + " " + f.Target
	if f.Off {
		s += " off"
	}
	return s
}

// SSHSpec is the forward as ssh's -L or -R takes it, its listener on the
// loopback address only.
func (f Forward) SSHSpec() (flag, spec string) {
	flag = "-R"
	if f.Local {
		flag = "-L"
	}
	return flag, "127.0.0.1:" + strconv.Itoa(f.Port) + ":" + f.Target
}

// ParseForward reads a forward as Line writes it.
func ParseForward(line string) (Forward, error) {
	name, rest, ok := strings.Cut(strings.TrimSpace(line), "=")
	name = strings.TrimSpace(name)
	f := strings.Fields(rest)
	if !ok || name == "" || len(f) < 4 || len(f) > 5 {
		return Forward{}, fmt.Errorf("%q is not name=host local|remote port target-host:port [off]", line)
	}
	fw := Forward{Name: name, Host: f[0], Target: f[3]}
	if strings.HasPrefix(fw.Host, "-") {
		return Forward{}, fmt.Errorf("%s: %q is no ssh host", name, fw.Host)
	}
	switch f[1] {
	case "local":
		fw.Local = true
	case "remote":
	default:
		return Forward{}, fmt.Errorf("%s: %q is neither local nor remote", name, f[1])
	}
	p, err := strconv.Atoi(f[2])
	if err != nil || p < 1 || p > 65535 {
		return Forward{}, fmt.Errorf("%s: %q is no port", name, f[2])
	}
	fw.Port = p
	h, tp, err := net.SplitHostPort(fw.Target)
	if n, perr := strconv.Atoi(tp); err != nil || h == "" || strings.HasPrefix(h, "-") || perr != nil || n < 1 || n > 65535 {
		return Forward{}, fmt.Errorf("%s: %q is not host:port", name, fw.Target)
	}
	if len(f) == 5 {
		if f[4] != "off" {
			return Forward{}, fmt.Errorf("%s: no option %q (off)", name, f[4])
		}
		fw.Off = true
	}
	return fw, nil
}
