package main

import (
	"bufio"
	"os"
	"path/filepath"
	"strings"

	"kero/internal/proto"
	"kero/internal/remote"
	"kero/internal/settings"
)

// gitHosts take git commands only, never a shell: no host of Lys's.
var gitHosts = map[string]bool{
	"github.com": true, "gitlab.com": true, "bitbucket.org": true,
	"ssh.dev.azure.com": true, "vs-ssh.visualstudio.com": true,
}

// sshHosts reads the aliases of an ssh config a shell can open on, as Lys
// 1.x listed them: each Host's names without a pattern, but those of git
// hosting, or of the user git.
func sshHosts(text string) []string {
	type block struct {
		names          []string
		hostName, user string
	}
	var blocks []*block
	var cur *block
	sc := bufio.NewScanner(strings.NewReader(text))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		key, val, _ := strings.Cut(strings.Join(strings.Fields(strings.Replace(line, "=", " ", 1)), " "), " ")
		switch strings.ToLower(key) {
		case "host":
			cur = &block{names: strings.Fields(val)}
			blocks = append(blocks, cur)
		case "match":
			cur = nil
		case "hostname":
			if cur != nil && cur.hostName == "" {
				cur.hostName = val
			}
		case "user":
			if cur != nil && cur.user == "" {
				cur.user = val
			}
		}
	}
	var out []string
	seen := map[string]bool{}
	for _, b := range blocks {
		for _, n := range b.names {
			target := strings.ToLower(b.hostName)
			if target == "" {
				target = strings.ToLower(n)
			}
			if strings.ContainsAny(n, "*?!") || b.user == "git" || gitHosts[target] || !remote.ValidName(n) || seen[n] {
				continue
			}
			seen[n] = true
			out = append(out, n)
		}
	}
	return out
}

// addSSHHosts adds the hosts of ~/.ssh/config to the configuration once,
// as Lys 1.x showed them all: a name taken already is left as it is, and
// one removed after does not come back.
func (a *App) addSSHHosts() {
	if a.prefs.SSHHosts {
		return
	}
	a.prefs.SSHHosts = true
	defer a.savePrefs()
	b, err := os.ReadFile(filepath.Join(proto.Home(), ".ssh", "config"))
	if err != nil {
		return
	}
	s := a.set.Clone()
	for _, n := range sshHosts(string(b)) {
		if s.Host(n) != nil {
			continue
		}
		h, err := settings.ParseHost(n + "=" + n)
		if err != nil {
			continue
		}
		s.Hosts = append(s.Hosts, h)
	}
	if len(s.Hosts) == len(a.set.Hosts) {
		return
	}
	if settings.Save(s) == nil {
		a.set, a.applied = s, s.Clone()
	}
}
