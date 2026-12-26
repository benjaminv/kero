# Lys

A terminal for coding agents, on macOS, Windows and Linux. Lys runs each agent, dev server or test watcher in its own session, groups sessions by project and shows which need you. Sessions keep running when the window closes, here or on a remote host.

Lys installs beside Kero and shares nothing with it: its own app, `lys` command, `lysd` service and settings folder.

## Credits

Lys is a modified version of Kero (https://github.com/egoist/kero) by EGOIST, MIT licence.

## Install

Download Lys from the [releases page](https://github.com/benjaminv/lys/releases), then choose **Lys › Install Command Line Tool…** to put `lys` on your `PATH`.

```sh
lys new -n fix-login -- claude
```

To run sessions on a Linux server, a Mac or a Windows PC, install the server build there, then add the machine in **Settings › Hosts**:

```sh
curl -fsSL https://github.com/benjaminv/lys/releases/latest/download/install-server.sh | sh
```

See the [docs](docs/index.md) for more. They still describe Kero, whose commands Lys takes under the name `lys`.

## Prior art

- [**Rex**](https://www.superlogical.com/rex/docs/installation): Mitchell Hashimoto's terminal and multiplexer in one native app, with sessions that persist through a server and a scriptable CLI.
- [**Herdr**](https://github.com/herdrdev/herdr): a terminal multiplexer for running many coding agents in one terminal, with agent status detection.

## License

MIT. See [LICENSE](LICENSE).
