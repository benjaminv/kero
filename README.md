# Lys

A native terminal workspace for macOS, for people who run coding agents on
their own machines and remote hosts over ssh and tmux.

Lys is a modified version of [Kero](https://github.com/egoist/kero) by EGOIST,
renamed from "Kero Remote" on 25 December 2026. It is not affiliated with or
endorsed by Kero or its author. Changes from Kero are listed in
[CHANGELOG.md](CHANGELOG.md) and in this repository's history.

## Features

- Native AppKit interface for projects, tabs, and split panes
- libghostty by default, with an optional Alacritty backend
- Integrated browser tabs and panes
- File tree, Git status, and editable diffs
- Command palette, project-wide file search, and local path links
- Remote hosts over ssh, with port forwards and a tmux sidebar that lists each host's sessions and Claude agents
- AI agents can delegate background work and coordinate across panes, with provider-reported status and human-controlled approvals

## Install

Download `Lys-darwin-arm64.app.tar.gz` from
[Releases](https://github.com/benjaminv/kero/releases), extract it to
/Applications, then run:

```sh
xattr -dr com.apple.quarantine "/Applications/Lys.app"
```

The app is ad-hoc signed, so macOS needs the quarantine flag cleared. The
source for each release is its tag in this repository.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md)

## License

GPLv3, as Kero. See [LICENSE](LICENSE).
