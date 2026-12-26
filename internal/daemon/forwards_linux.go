package daemon

import "syscall"

// setDeathSignal ends a forward's ssh with kerod, however kerod ends.
func setDeathSignal(a *syscall.SysProcAttr) { a.Pdeathsig = syscall.SIGTERM }
