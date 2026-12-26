package settings

import "testing"

func TestParseForward(t *testing.T) {
	f, err := ParseForward("Engine dash=oracle local 7420 10.0.0.5:7420")
	if err != nil || f.Name != "Engine dash" || !f.Local || f.Port != 7420 || f.Target != "10.0.0.5:7420" || f.Off {
		t.Fatalf("%+v %v", f, err)
	}
	if f.Line() != "Engine dash=oracle local 7420 10.0.0.5:7420" {
		t.Errorf("Line %q", f.Line())
	}
	if flag, spec := f.SSHSpec(); flag != "-L" || spec != "127.0.0.1:7420:10.0.0.5:7420" {
		t.Errorf("spec %s %s", flag, spec)
	}
	r, err := ParseForward("back=pi remote 2222 127.0.0.1:22 off")
	if err != nil || r.Local || !r.Off {
		t.Fatalf("%+v %v", r, err)
	}
	for _, bad := range []string{"x=pi local 0 a:1", "x=pi up 1 a:1", "x=pi local 1 a", "x=-oProxy local 1 a:1", "x=pi local 1 -a:1", "x=pi local 1 a:1 on"} {
		if _, err := ParseForward(bad); err == nil {
			t.Errorf("%q parsed", bad)
		}
	}
}
