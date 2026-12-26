//go:build !windows && !linux

package daemon

import "syscall"

func setDeathSignal(*syscall.SysProcAttr) {}
