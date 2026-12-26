package main

import (
	"testing"

	"kero/internal/proto"
	"kero/internal/settings"
	"kero/locales"

	"github.com/egoist/mygo/ui"
)

func TestV1Forwards(t *testing.T) {
	fs := v1Forwards(`[[tunnel]]
name = "Engine dash"
host = "oracle"
direction = "local"
local-port = 7420
remote-host = "10.0.0.5"
remote-port = 7420
enabled = true

[[tunnel]]
name = "A1 back"
host = "oracle"
direction = "remote"
local-host = "127.0.0.1"
local-port = 22
remote-port = 2222
enabled = false
`)
	if len(fs) != 2 {
		t.Fatalf("%+v", fs)
	}
	if got := fs[0].Line(); got != "Engine dash=oracle local 7420 10.0.0.5:7420" {
		t.Errorf("local: %q", got)
	}
	if got := fs[1].Line(); got != "A1 back=oracle remote 2222 127.0.0.1:22 off" {
		t.Errorf("remote: %q", got)
	}
}

// Settings › Port Forwarding lists each forward with how its kerod says
// it stands.
func TestForwardsPage(t *testing.T) {
	a := testApp(t)
	for _, l := range []string{"Engine dash=oracle local 7420 10.0.0.5:7420", "Next=oracle local 3074 localhost:3074", "Back=pi remote 2222 127.0.0.1:22 off", "Bad=zz local 17998 localhost:22"} {
		f, err := settings.ParseForward(l)
		if err != nil {
			t.Fatal(err)
		}
		a.set.Forwards = append(a.set.Forwards, f)
	}
	a.local().forwards = []proto.ForwardState{
		{Line: "Engine dash=oracle local 7420 10.0.0.5:7420", State: "open"},
		{Line: "Next=oracle local 3074 localhost:3074", State: "busy"},
		{Line: "Bad=zz local 17998 localhost:22", State: "failed", Detail: "ssh: Could not resolve hostname zz"},
	}
	a.ss.page = "forwards"
	tt := ui.NewTester(a.settingsView, 820, 760)
	tt.Frame()
	shot(t, tt, "settings-forwards")
	for _, want := range []string{"Engine dash", "Open", locales.ForwardBusy("3074"), "Failed: ssh: Could not resolve hostname zz", "Off"} {
		if !tt.HasText(want) {
			t.Errorf("no %q: %q", want, tt.Texts())
		}
	}
}
