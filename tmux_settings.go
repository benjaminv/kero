package main

import (
	"strings"

	"kero/internal/proto"
	"kero/locales"

	"github.com/egoist/mygo/ui"
)

// tmuxSetupState is Lys's tmux setup on a host: the report its kerod's
// tmux.setup last gave, and whether one is under way.
type tmuxSetupState struct {
	busy  bool
	items []proto.TmuxSetupItem
	err   string
}

// tmuxSetupGroup is Settings › Hosts' tmux setup: a row a machine, which
// checks it, sets it up, and shows what its report says.
func (a *App) tmuxSetupGroup(c *ui.Context, pal *palette) {
	settingsGroup(c, pal, locales.SetTmuxSetup(), locales.SetTmuxSetupDetail(), func() {
		for _, h := range a.hosts {
			a.tmuxSetupRow(c, pal, h)
		}
	})
}

func (a *App) tmuxSetupRow(c *ui.Context, pal *palette, h *host) {
	st := &h.setup
	settingRow(c, pal, h.label(), tmuxSetupSummary(st), func() {
		ui.Row(c).Gap(6).Children(func() {
			if button(c, "tmux-check-"+h.name, locales.TmuxSetupCheck(), "", false, pal) && !st.busy {
				a.runTmuxSetup(h, "status")
			}
			if button(c, "tmux-apply-"+h.name, locales.TmuxSetupApply(), "", true, pal) && !st.busy {
				a.runTmuxSetup(h, "apply")
			}
		})
	})
	if len(st.items) == 0 {
		return
	}
	ui.Column(c.Key("tmux-items-"+h.name)).Gap(3).Padding(0, 0, 10, 0).Children(func() {
		for _, it := range st.items {
			if it.Key == "os" || it.Key == "settings" {
				continue
			}
			fg := pal.textMuted
			if tmuxSetupProblem(it.State) {
				fg = pal.danger
			} else if tmuxSetupNeeded(it.State) {
				fg = pal.attention
			}
			ui.Row(c).Gap(10).Children(func() {
				ui.Text(c, tmuxSetupTitle(it.Key)).FontSize(12).TextColor(pal.text).Width(190).SingleLine().Ellipsis("…")
				ui.Text(c, it.State).FontSize(12).TextColor(fg).Width(80).SingleLine()
				ui.Text(c, it.Detail).FontSize(12).TextColor(pal.textFaint).SingleLine().Ellipsis("…").Shrink(1).MinWidth(0)
			})
		}
	})
}

// runTmuxSetup runs the tmux setup on a host's kerod, which runs it there.
func (a *App) runTmuxSetup(h *host, mode string) {
	cl := h.cl
	if cl == nil {
		h.setup.err = locales.HostNotConnected(h.label())
		return
	}
	h.setup.busy, h.setup.err = true, ""
	go func() {
		var items []proto.TmuxSetupItem
		err := cl.Call("tmux.setup", proto.TmuxSetupParams{Mode: mode}, &items)
		a.update(func() {
			h.setup.busy = false
			if err != nil {
				h.setup.err = err.Error()
				return
			}
			h.setup.items = items
			// What apply changed reads as set up only once checked again.
			if mode == "apply" {
				a.runTmuxSetup(h, "status")
			}
		})
	}()
}

func tmuxSetupSummary(st *tmuxSetupState) string {
	switch {
	case st.busy:
		return locales.TmuxSetupRunning()
	case st.err != "":
		return st.err
	case len(st.items) == 0:
		return locales.TmuxSetupNotChecked()
	}
	needed, problems := 0, 0
	for _, it := range st.items {
		switch {
		case tmuxSetupProblem(it.State):
			problems++
		case tmuxSetupNeeded(it.State):
			needed++
		}
	}
	var parts []string
	if needed > 0 {
		parts = append(parts, locales.TmuxSetupNeeded(needed))
	}
	if problems > 0 {
		parts = append(parts, locales.TmuxSetupProblems(problems))
	}
	if len(parts) == 0 {
		return locales.TmuxSetupReady()
	}
	return strings.Join(parts, " · ")
}

func tmuxSetupNeeded(state string) bool {
	return state == "missing" || state == "differs" || state == "needed" || state == "unloaded" || state == "disabled"
}

func tmuxSetupProblem(state string) bool {
	switch state {
	case "broken", "fails", "unknown", "error", "warning":
		return true
	}
	return false
}

// tmuxSetupTitle names a piece of the setup's report: the file or the
// program it is, as the report names most.
func tmuxSetupTitle(key string) string {
	switch key {
	case "tools":
		return "tmux, git, jq"
	case "plugin:tmux-resurrect":
		return "tmux-resurrect"
	case "plugin:tmux-continuum":
		return "tmux-continuum"
	case "patch":
		return "tmux-resurrect patch"
	case "hook":
		return "Claude Code hook"
	case "kero-conf":
		return "~/.config/kero/tmux.conf"
	case "tmux-conf":
		return "~/.tmux.conf"
	case "agent:save", "agent:server", "agents":
		return "login agent " + strings.TrimPrefix(key, "agent:")
	}
	return strings.TrimPrefix(key, "script:")
}
