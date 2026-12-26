package main

import (
	"bufio"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"kero/internal/proto"
	"kero/internal/settings"
	"kero/locales"

	"github.com/egoist/mygo/ui"
)

// forwardDraft is the Port Forwarding page's form.
type forwardDraft struct {
	name, host, port, target string
	dir                      string // local or remote
	err                      string
}

// forwardsPage is Settings › Port Forwarding: the configuration's forward
// lines, which this machine's kerod keeps open, with how each stands.
func (a *App) forwardsPage(c *ui.Context, pal *palette) {
	states := map[string]proto.ForwardState{}
	for _, st := range a.local().forwards {
		states[st.Line] = st
	}
	settingsGroup(c, pal, locales.SetForwards(), locales.SetForwardsDetail(), func() {
		if len(a.set.Forwards) == 0 {
			settingRow(c, pal, locales.SetForwardsNone(), locales.SetForwardsNoneDetail(), func() {})
		}
		for i, f := range a.set.Forwards {
			a.forwardRow(c, pal, i, f, states[f.Line()])
		}
	})
	settingsGroup(c, pal, locales.SetForwardAdd(), "", func() {
		d := &a.ss.forward
		if d.dir == "" {
			d.dir = "local"
		}
		ui.Row(c).Padding(10, 0, 0, 0).Gap(8).AlignItems(ui.Center).Children(func() {
			segmented(c, "fw-dir", &d.dir, []string{"local", "remote"}, []string{locales.SetForwardLocal(), locales.SetForwardRemote()})
			textField(c, "fw-name", &d.name, locales.SetForwardName(), 0, pal).OnSubmit(a.addForward)
			textField(c, "fw-host", &d.host, locales.SetForwardHost(), 150, pal).Font("monospace").OnSubmit(a.addForward)
		})
		ui.Row(c).Padding(8, 0, 10, 0).Gap(8).AlignItems(ui.Center).Children(func() {
			textField(c, "fw-port", &d.port, locales.SetForwardPort(), 80, pal).Font("monospace").OnSubmit(a.addForward)
			textField(c, "fw-target", &d.target, locales.SetForwardTarget(), 0, pal).Font("monospace").OnSubmit(a.addForward)
			if fieldButton(c, "fw-add", locales.CommonAdd(), true, pal) {
				a.addForward()
			}
		})
		if d.err != "" {
			ui.Text(c, d.err).FontSize(12).TextColor(pal.danger).Padding(0, 0, 10, 0)
		}
	})
}

func (a *App) forwardRow(c *ui.Context, pal *palette, i int, f settings.Forward, st proto.ForwardState) {
	line := locales.SetForwardRemoteLine(f.Host, strconv.Itoa(f.Port), f.Target)
	if f.Local {
		line = locales.SetForwardLocalLine(strconv.Itoa(f.Port), f.Target, f.Host)
	}
	status, col := locales.ForwardConnecting(), pal.textMuted
	switch {
	case f.Off:
		status, col = locales.ForwardOff(), pal.textFaint
	case st.State == "open":
		status, col = locales.ForwardOpen(), pal.done
	case st.State == "busy":
		status, col = locales.ForwardBusy(strconv.Itoa(f.Port)), pal.attention
	case st.State == "failed":
		status, col = locales.ForwardFailed(st.Detail), pal.danger
	}
	if groupRows++; groupRows > 1 {
		ui.Box(c).Height(1).Shrink(0).Background(pal.text.Alpha(0.07))
	}
	ui.Row(c.Key("fw-"+strconv.Itoa(i)+f.Line())).Padding(10, 0).Gap(10).AlignItems(ui.Center).Children(func() {
		ui.Column(c).Grow(1).MinWidth(0).Gap(3).Children(func() {
			ui.Text(c, f.Name).FontSize(13).TextColor(pal.text).SingleLine().Ellipsis("…")
			ui.Text(c, line).FontSize(12).Font("monospace").TextColor(pal.textMuted).SingleLine().Ellipsis("…")
			ui.Text(c, status).FontSize(12).TextColor(col).SingleLine().Ellipsis("…")
		})
		on := !f.Off
		key := f.Line()
		toggle(c.Key("on"), &on, pal).OnClick(func() { a.editForward(key, func(f *settings.Forward) bool { f.Off = !on; return true }) })
		iconButton(c, "remove", closeIcon, locales.ForwardRemove(), pal, func() {
			a.editForward(key, func(*settings.Forward) bool { return false })
		})
	})
}

// editForward changes the forward of a line, or removes it when edit
// returns false.
func (a *App) editForward(line string, edit func(*settings.Forward) bool) {
	s := a.set.Clone()
	for i := range s.Forwards {
		if s.Forwards[i].Line() == line {
			if edit(&s.Forwards[i]) {
				break
			}
			s.Forwards = append(s.Forwards[:i], s.Forwards[i+1:]...)
			break
		}
	}
	a.set = s
}

// addForward adds the forward of the page's form.
func (a *App) addForward() {
	d := &a.ss.forward
	name := strings.ReplaceAll(strings.TrimSpace(d.name), "=", "-")
	host, port, target := strings.TrimSpace(d.host), strings.TrimSpace(d.port), strings.TrimSpace(d.target)
	if host == "" || port == "" || target == "" {
		d.err = locales.SetForwardNeedsFields()
		return
	}
	if name == "" {
		name = host + " " + port
	}
	f, err := settings.ParseForward(name + "=" + host + " " + d.dir + " " + port + " " + target)
	if err != nil {
		d.err = err.Error()
		return
	}
	for _, o := range a.set.Forwards {
		if f.Local && o.Local && o.Port == f.Port {
			d.err = locales.SetForwardPortTaken(port, o.Name)
			return
		}
	}
	s := a.set.Clone()
	s.Forwards = append(s.Forwards, f)
	a.set = s
	*d = forwardDraft{dir: d.dir}
}

// addV1Forwards adds Lys 1.x's port forwards (~/.config/kero/tunnels.toml)
// to the configuration once, each on or off as it was there.
func (a *App) addV1Forwards() {
	if a.prefs.Forwards {
		return
	}
	a.prefs.Forwards = true
	defer a.savePrefs()
	b, err := os.ReadFile(filepath.Join(proto.Home(), ".config", "kero", "tunnels.toml"))
	if err != nil {
		return
	}
	s := a.set.Clone()
	have := map[string]bool{}
	for _, f := range s.Forwards {
		have[f.Line()] = true
	}
	for _, f := range v1Forwards(string(b)) {
		if l := f.Line(); !have[l] {
			have[l] = true
			s.Forwards = append(s.Forwards, f)
		}
	}
	if len(s.Forwards) == len(a.set.Forwards) {
		return
	}
	if settings.Save(s) == nil {
		a.set, a.applied = s, s.Clone()
	}
}

// v1Forwards reads Lys 1.x's tunnels.toml: [[tunnel]] tables of name,
// host, direction, local-host, local-port, remote-host, remote-port and
// enabled. A table it can't make a forward of is left out.
func v1Forwards(text string) []settings.Forward {
	var out []settings.Forward
	var t map[string]string
	flush := func() {
		if t == nil {
			return
		}
		local := t["direction"] != "remote"
		port, target := t["local-port"], t["remote-host"]+":"+t["remote-port"]
		if t["remote-host"] == "" {
			target = "localhost:" + t["remote-port"]
		}
		if !local {
			lh := t["local-host"]
			if lh == "" {
				lh = "127.0.0.1"
			}
			port, target = t["remote-port"], lh+":"+t["local-port"]
		}
		name := strings.ReplaceAll(t["name"], "=", "-")
		if name == "" {
			name = t["host"] + " " + port
		}
		dir := "remote"
		if local {
			dir = "local"
		}
		line := name + "=" + t["host"] + " " + dir + " " + port + " " + target
		if t["enabled"] == "false" {
			line += " off"
		}
		if f, err := settings.ParseForward(line); err == nil {
			out = append(out, f)
		}
	}
	sc := bufio.NewScanner(strings.NewReader(text))
	for sc.Scan() {
		l := strings.TrimSpace(sc.Text())
		switch {
		case l == "[[tunnel]]":
			flush()
			t = map[string]string{}
		case strings.HasPrefix(l, "["):
			flush()
			t = nil
		case t != nil && l != "" && !strings.HasPrefix(l, "#"):
			k, v, ok := strings.Cut(l, "=")
			if !ok {
				continue
			}
			v = strings.TrimSpace(v)
			if uq, err := strconv.Unquote(v); err == nil {
				v = uq
			}
			t[strings.TrimSpace(k)] = v
		}
	}
	flush()
	return out
}
