# Changelog

All notable changes to kero. This file is the **source of truth for the release
notes shown in the in-app updater**: [`scripts/release.ts`](scripts/release.ts)
extracts the section whose heading matches the version being released
(`MARKETING_VERSION`) and publishes it next to the update, so Sparkle shows it in
the update prompt.

Format follows [Keep a Changelog](https://keepachangelog.com). Add a new
`## [<version>]` section at the top for each release, matching the version you
set in the Xcode project.

Write release notes for the final product users receive, not the development
history. When a feature is still unreleased, fold its fixes and refinements into
the original feature bullet instead of adding separate entries for them.

## [1.5.3]

- tmux's status bar at the bottom of a pane now meets the pane's rounded corners

## [1.5.2]

- A remote machine's host tag in the sidebar no longer runs into its agent count

## [1.5.1]

- The selected project in the sidebar shows as a raised card
- Remote machines in the sidebar are tagged with their host colour, matching their pane headers

## [1.5.0]

- Settings has a new layout: pages listed on the left with a search field, settings in rounded groups with the control at the end of each row, and a link to open the config file
- Searching Settings shows only the pages with a match and highlights the matching settings
- The welcome window's Settings > Hosts link opens the Hosts page

## [1.4.0]

- Every pane, a single pane too, is a rounded card with its own header: the title, an ssh pane's host in its own colour and its folder, and the program in the foreground ("tmux: client" for a terminal attached to tmux)
- Split Right and Split Down show when the pointer is over a single pane; with several panes, Zoom and Close Pane join them
- Panes you're not in fade back instead of the others carrying a blue outline
- tmux's status bar no longer shows square corners past a pane's rounded edge

## [1.3.1]

- The Welcome to Lys window is cleaner: it opens by saying what Lys is, leads with agent names when installing the skill, explains a failed host test in one plain sentence, and fills a host's name from the first part of its address
- The amber agent dot is now called Needs input

## [1.3.0]

- Agent dots in the sidebar show four states: blue working, amber waiting for you, red stopped on an API error, grey idle. Run Set Up tmux in Settings > Hosts on each host to turn on amber and red
- Clicking an agent or tmux session on a remote host opens it in a new tab, connected over ssh and attached to tmux
- Dragging an agent or tmux session shows a line where it will land, and you can drop it between any two rows
- The Welcome to Lys window lists the hosts found in your ssh config, fills in a host's name from its address, and tests a host before adding it
- After a restart, Claude panes set up by Set Up tmux resume the right conversation, and `claude agents` panes come back as they were

## [1.2.0]

- A Welcome to Lys window on first launch shows how the sidebar lists hosts, tmux sessions and agents, offers to install the agent skill, and lets you add an ssh host. Open it again any time from Help > Welcome to Lys…

## [1.1.0]

- Type `lys` in a Lys terminal to drive panes and agents; `kero` still works
- The agent skill is now called lys-automation. With AI turned on in Settings, Lys replaces the kero-automation skill it installed with lys-automation the first time it opens

## [1.0.0]

- Kero Remote is now Lys, with a new icon. Your projects, hosts, port forwards and sidebar layout carry over on first launch
- To switch: quit Kero Remote, extract Lys.app to /Applications, open it once, then delete Kero Remote.app. macOS asks again for notification and other permissions, and Lys needs pinning in the Dock again
- Terminals already open in tmux keep pointing at Kero Remote until you open a new one: the `kero` command and the ssh helper work again in new terminals

## [0.1.48-remote.13]

- Manage tmux from the sidebar: right-click a machine for "New tmux Session…" and "Reopen Closed Agent…"; a session for "New Claude Agent…", "Hide Session" and "Kill Session…"; an agent for "Move to Session" and "Close Window…"
- Drag an agent onto another session to move its tmux window there
- "Reopen Closed Agent…" brings back a Claude conversation closed in the last 30 days, in its folder, even if its session was killed
- Claude sessions now come back in the right window after a restart even when tmux renumbers windows after one closes (run "Set Up tmux…" on each host to pick this up)
- Clicking an agent in the sidebar switches to it straight away

## [0.1.48-remote.12]

- In the sidebar, right-click a tmux session to rename it, or a Claude agent to rename its session (Kero types /rename while its prompt is empty)
- Drag an agent onto another in its session to move its tmux window there, or drag a session heading to reorder sessions; Claude sessions still come back in the right window after a restart
- Claude sessions opened from the sidebar are now recorded under their tmux session's own name, so they come back after a restart even when Kero's linked session is gone (run "Set Up tmux…" on each host to pick this up)
- The "Set Up tmux…" sheet no longer shows settings that don't apply while it checks a host

## [0.1.48-remote.11]

- "Set Up tmux…" in Settings > Hosts now works on remote hosts too, over ssh: on Linux hosts it also shows whether tmux keeps running after you log out

## [0.1.48-remote.10]

- Settings > Hosts can set up tmux on This Mac ("Set Up tmux…"), so tmux sessions and the Claude sessions in them come back after a restart: it shows what is in place, checks everything before changing anything, backs up each file it changes, and never restarts tmux

## [0.1.48-remote.9]

- Settings has a Hosts page: every ~/.ssh/config host plus hosts you add by hand (address, port, jump host), which also appear in the New Project On menu
- Any host can have a default folder that new projects on a Linux host open in
- Connect Once opens a project on an address without saving it; Test Connection checks a host, and each host shows whether tmux keeps running after you log out

## [0.1.48-remote.8]

- Settings > Port Forwarding shows more forwards at once (up to six before it scrolls), its Forward and Status columns can be resized and keep their widths, and long names are shortened in the middle

## [0.1.48-remote.7]

- The sidebar fits any width: long tmux session names are cut short instead of pushing the list off the left edge
- Agents shown from a tmux session that has closed no longer pile up ever-longer session names

## [0.1.48-remote.6]

- The + at the bottom of the sidebar always asks which machine to open a new project on, listing every host in ~/.ssh/config (except git hosting such as github.com) even when none is connected

## [0.1.48-remote.5]

- A Claude Code agent in tmux keeps its name in the sidebar after Claude restarts in its pane, instead of showing the tmux session's name

## [0.1.48-remote.4]

- The sidebar lists each project once, under its own name or its folder's name rather than the focused terminal's title, with the machines its terminals run on and how many ("This Mac 3 · pi 1")
- A Machines section lists This Mac and every connected remote, highlights the one the focused pane runs on, and focuses that machine's last-used terminal when clicked
- Each machine lists the Claude Code agents running in tmux there, grouped by tmux session, with a dot that lights up while an agent works; clicking one switches the Kero terminal attached to that tmux to it, or opens a tab named after the agent, and the agent on screen is highlighted
- Tabs whose terminals run on a remote machine show that machine's name

## [0.1.48-remote.3]

- The sidebar groups projects by machine: This Mac is always listed, and a project whose terminal is connected over SSH moves under that machine, named from ~/.ssh/config, with a dot showing whether the connection is up; each machine's + opens a new project already connected there, and once a remote is connected the + at the bottom of the sidebar asks which machine to open the project on

## [0.1.48-remote.2]

- Paste images into Claude Code and other image-aware terminal apps running over SSH: Cmd-V or Ctrl-V uploads the copied image to the remote machine and pastes its path
- Mouse movement no longer types junk into the local shell after an SSH connection drops

## [0.1.48-remote.1]

- Kero Remote no longer checks for updates or offers upstream Kero releases; the Check for Updates command and the Updates settings are gone from that build
- Keep saved port forwards open in the background from Settings → Port Forwarding, so other apps such as a remote desktop client or a browser can reach a remote machine without a terminal connected; a forward can also run the other way, letting the remote machine reach a port on this Mac such as its own ssh; forwards use your ssh keys and ~/.ssh/config, reconnect after sleep or a network drop, and show their status in words
- Work on a remote machine over SSH: when a terminal pane runs `ssh`, the Files, Git, and Info panels, the editor, and the diff viewer follow the remote machine and its working directory, remote listening ports can be forwarded, on the same port number when it is free on this Mac, and opened locally, and open remote files stay readable but read-only if the connection drops

## [0.1.48]

- Fix a crash when git status includes a file removed from the index but still present on disk

## [0.1.47]

- Let dictation and other accessibility tools enter text in terminal panes
- Choose a block, bar, or underline terminal cursor, with or without blinking
- Respect the selected System, Light, or Dark appearance when Kero launches
- Stop inferring coding-agent progress from terminal text, preventing false Working, Blocked, and Done states from ordinary terminal output

## [0.1.46]

- Fix new terminal panes failing to start a shell after hours of coding-agent use: the Ghostty backend's screen exports leaked two file descriptors each, exhausting the process descriptor table

## [0.1.45]

- Automate project-scoped panes and coding agents from Kero terminals with guarded `+pane` and `+agent` commands, one-click AI setup, semantic status badges, completion notifications, and attention navigation

## [0.1.44]

- Prevent a rare crash while using the Ctrl-Tab switcher

## [0.1.43]

- Command-click local file paths in the terminal to reveal them in Finder, or Command-right-click paths and URLs to open them in new file or browser tabs and panes
- Alacritty terminal panes now move the mouse pointer the way Ghostty panes do: programs can set shapes with OSC 22, mouse-reporting apps show the arrow, and a terminal reset restores the text cursor

## [0.1.42]

- Drag a tab onto the current tab's content to turn it into a split pane

## [0.1.41]

- Fix diff controls and content sometimes using the wrong appearance when Kero follows the system theme

## [0.1.40]

- Edit live worktree changes directly in the diff view, with remembered Review/Edit and Unified/Split controls plus normal save/discard handling
- Fix modified special keys and application-keypad input in Alacritty terminals, including Shift-Enter for multiline prompts in Claude Code
- Fix: Show a green Clean status for unchanged repositories and include untracked files in the toolbar's added-line count
- Clicking a terminal notification activates Kero and jumps to the session that posted it
- Fix desktop notifications from Grok and other OSC 777 clients when using the Alacritty terminal backend
- Close all open files or diffs from the tab bar context menu
- Improve the Recent Commits view in git panel
- Show filename-aware Material icons across file trees, Git file lists, tabs, panes, previews, and file search

## [0.1.39]

- Show the active Git branch and aggregate added/deleted line counts in a toolbar below the active tab, with searchable branch switching, quick access to changed-file diffs, and a setting to show or hide the toolbar (hidden by default)
- Register sound for terminal notifications so System Settings shows Play sound and alerts can chime, including for installs that already allowed notifications

## [0.1.38]

- Terminal notifications play the system sound
- Browser tabs now use a modern Safari user agent, fixing sites such as Bilibili that otherwise report an outdated browser

## [0.1.37]

- Keep the left sidebar toggle available in the main header while the sidebar is hidden
- Adjust sidebar project typography scaling

## [0.1.36]

- The Files panel now shows repository status with colored filenames and badges, including dimmed Git-ignored files
- Switch directly to tabs with Ctrl+1–9, without also holding Shift

## [0.1.35]

- Add per-pane live titles and split controls in split layouts
- Splitting a pane now divides only the focused pane, preserving the size of neighboring panes in nested layouts
- The Ctrl-Tab switcher now lists tabs in the order you last used them and opens already pointing at the previous tab, so a quick Ctrl-Tab flips between the two tabs you're working in

## [0.1.34]

- Show terminal titles verbatim while keeping sidebar project rows stable as titles update or hover controls appear
- Follow the terminal's foreground job into another checkout: when an agent
  switches to its own git worktree, Files, Git and Info re-root to it
- Settings font preview now reflects “Thicken font strokes”
- Prevent terminal tabs from crashing after switching sessions or resizing during a partial redraw
- Files created in a terminal now use your system's default permissions instead of being made private to your user

## [0.1.33]

- Fix: never set `LANG` env for the terminal session

## [0.1.32]

- Add native English, Simplified Chinese, and Japanese localization throughout the app, with a language picker in Settings
- Search and open files from the project directory in the command palette
- Open native browser tabs and split panes from the command palette or terminal/editor context menus, with a combined address/search field, navigation controls, page sharing, and restored URLs

## [0.1.31]

- File previews now refresh after files are changed outside Kero
- Option-key characters from macOS input sources such as Polish Pro now work in terminals; users who prefer terminal Meta bindings can opt in under Settings → Terminal

## [0.1.30]

- Fix Chinese IME under Alacritty backend
- Reduce hidden Ghostty tab renderer memory

## [0.1.29]

- Add `kero` command: run `kero` in any Kero terminal to create a project in the current directory, optionally with an argv to run directly (`kero vim ~/foo.js`); `kero +themes` browses themes with a live app-wide preview and saves the selection on Return
- The Git panel now refreshes after commands and when Kero regains focus instead of polling continuously in the background

## [0.1.28]

- Tweak some UI colors

## [0.1.27]

- Choose which terminal emulator drives new panes in Settings → Terminal → Backend. Ghostty remains the default, with a new Alacritty backend
- Configure the left and right sidebar font size in Settings

## [0.1.26]

- Opening the Ctrl-Tab switcher no longer highlights whichever tab happens to be under the stationary pointer
- The Processes list no longer shows `<defunct>` entries: those are exited children waiting to be reaped, not something you can see output from or kill
- Opening a large diff no longer freezes the window: diffs render only the rows on screen and highlight them off the main thread
- The font setting now applies to the diff viewer too, so diffs match the terminal and the editor
- Sessions you never open no longer cost any GPU memory. Reopening a window used to draw every restored session straight away, holding a full-size buffer for each whether you looked at it or not; now a pane claims one only when you first view it, and claims one buffer less than before. A pane you have already viewed keeps its buffer until you close it — switching away stops it drawing, but does not hand the memory back.

## [0.1.25]

- Add a tab switcher (ctrl-tab) to switch between tabs
- Add audio input support for CLIs that might need it

## [0.1.24]

- set TERM_PROGRAM to ghostty to get image rendering support

## [0.1.23]

- Fix pasting clipboard images into image-aware TUIs such as Grok, and paste Finder-copied files as shell-safe absolute paths (#20)

## [0.1.22]

- Add “Open in Kero” to Finder’s folder context menu, opening each selected folder as a project with its terminal started there
- Full-screen programs with their own background color (vim, htop, TUIs) now fill the terminal pane: the padding around the grid takes on the adjacent content's background instead of always showing the theme background, leaving only a hairline frame at the pane edges
- Fix non-ASCII rendering in git diff view
- Allow to rename session tabs

## [0.1.21]

- Anchor the file tree and Git panel to the project directory — the closest git repository containing the terminal's directory — so they no longer re-root every time you `cd` inside a repo; outside a repository they keep following the terminal as before
- Add "Set Project Directory…" to the project's context menu to pin a fixed directory for these panels ("Use Automatic Directory" reverts); the pin is remembered across relaunches
- Info panel: the Directory section is now split into Current Directory (the shell's live cwd, shown when it differs) and Project Directory, marked "(AUTO)" while derived automatically, with a "?" popover explaining both modes
- Remember sidebar layout across relaunches: each window restores whether the left and right sidebars were open and which right panel (Files/Git/Info) was selected

## [0.1.20]

- Security: stop terminal programs from silently reading your clipboard — an OSC 52 escape sequence (for example from a remote SSH host) could previously read the macOS clipboard without any prompt; kero now asks for confirmation first, matching the Ghostty app default (#8)
- Warn before pasting text that looks like it could execute commands, matching Ghostty's paste protection
- Add color themes: Settings → Colors picks a theme per appearance — kero's Default Light/Dark plus all 485 bundled Ghostty themes — recoloring the terminal, window chrome, sidebars, and editor live. The built-in Defaults keep the GitHub palette and translucent sidebar; every other theme colors the sidebar too
- Fix fuzzy-looking terminal text: font thickening was unintentionally always on, making glyphs heavier and softer than stock Ghostty
- Add a "Thicken font strokes" toggle in Settings → Font for those who prefer the heavier rendering

## [0.1.19]

- Fix a releasing signing issue

## [0.1.18]

- Fix max height of settings window

## [0.1.17]

- Add pane zoom: ⇧⌘↩ toggles the focused pane filling the tab, with a header button indicating the state and exiting zoom
- Add shortcuts to cycle pane focus (⌘[ / ⌘]), resize panes (⌃⌘ arrows) and equalize panes (⌃⌘=)

## [0.1.16]

- Tweaks shortcut description for toggling right sidebar

## [0.1.15]

- Fix potential memory leak

## [0.1.14]

- Add theme setting to force light or dark theme

## [0.1.13]

- Make editor full height
- Tweaks sidebar

## [0.1.12]

- Fix TSX highlight

## [0.1.10]

- fix git panel

## [0.1.9]

- Fix CPU usage spike due to libghostty intergration bug

## [0.1.8]

- Use libghostty

## [0.1.7]

- Remove GPU rendering temporarily

## [0.1.6]

- Fix window maximizing
- Shortcut for left sidebar: cmd-b

## [0.1.5]

- Double-click the title bar to zoom the window (honors the system "double-click a window's title bar to" setting)
- fix gpu rendering

## [0.1.4]

- Add "Session Contents Restored" divider to restored terminals
- set TERM_PROGRAM to Kero
- fix embedded language highlighting in markdown

## [0.1]

### Added

- Initial release.
