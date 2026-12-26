package cli

import "errors"

func tmuxAttach([]string) error { return errors.New("tmux is not supported on Windows") }
