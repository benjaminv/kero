package update

import "testing"

// The server build is Lys's: its archives, the lys inside them and the
// marker of its install, from Lys's releases, never Kero's.
func TestServerBuildIsLys(t *testing.T) {
	if Repo != "benjaminv/lys" {
		t.Errorf("Repo = %q", Repo)
	}
	for _, c := range []struct{ goos, asset, exe string }{
		{"linux", "lys-server-2.0.0-linux-amd64.tar.gz", "lys"},
		{"windows", "lys-server-2.0.0-windows-amd64.zip", "lys.exe"},
	} {
		if got := Asset("2.0.0", c.goos, "amd64"); got != c.asset {
			t.Errorf("Asset(%s) = %q, want %q", c.goos, got, c.asset)
		}
		if got := exe(c.goos); got != c.exe {
			t.Errorf("exe(%s) = %q, want %q", c.goos, got, c.exe)
		}
	}
	if Marker != ".lys-server" || oldSuffix != ".lys-old" {
		t.Errorf("Marker %q, oldSuffix %q", Marker, oldSuffix)
	}
}
