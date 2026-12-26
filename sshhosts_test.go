package main

import (
	"slices"
	"testing"
)

func TestSSHHosts(t *testing.T) {
	cfg := `Host oracle
  HostName 10.0.0.1
  User ubuntu
Host github.com
  HostName github.com
Host gh-work
  HostName github.com
  User git
Host pi mini
  User me
Host *.internal !x
Host=air
Match host foo
  User git
`
	if got, want := sshHosts(cfg), []string{"oracle", "pi", "mini", "air"}; !slices.Equal(got, want) {
		t.Errorf("sshHosts = %q, want %q", got, want)
	}
}
