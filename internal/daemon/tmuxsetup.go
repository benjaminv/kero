package daemon

import (
	"context"
	"errors"
	"os"
	"sync"

	"kero/internal/proto"
	"kero/internal/tmuxsetup"
)

// tmuxSetupMu keeps to one run of the tmux setup at a time: two would
// write the same files.
var tmuxSetupMu sync.Mutex

// tmuxSetup runs Lys's tmux setup on this machine (proto.TmuxSetupParams).
func (d *Daemon) tmuxSetup(p proto.TmuxSetupParams) ([]proto.TmuxSetupItem, error) {
	o := tmuxsetup.Options(p.Options)
	if !tmuxSetupMu.TryLock() {
		return nil, errors.New("the tmux setup is already running")
	}
	defer tmuxSetupMu.Unlock()
	items, err := tmuxsetup.Run(context.Background(), p.Mode, o, os.Environ())
	if err != nil {
		return nil, err
	}
	out := make([]proto.TmuxSetupItem, len(items))
	for i, it := range items {
		out[i] = proto.TmuxSetupItem(it)
	}
	return out, nil
}
