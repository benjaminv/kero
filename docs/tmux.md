---
title: tmux
description: How Lys shows the agents you run in tmux, and opens their windows.
---

# tmux

Lys lists the windows of each machine's tmux in the sidebar, under that machine's projects. There's a group for each tmux session. Each window's row shows its agent's task and status, the same as a session that runs in Lys.

## Opening a window

Click a window's row to open it in a Lys session. Click another row and that session moves to the new window. A session you renamed keeps your name.

Lys opens a window through a tmux session of its own that is linked to yours (`work-lys-ab12` for `work`). Your other tmux clients stay on the window they were showing. tmux deletes the linked session once nothing shows it. Lys also removes any linked session that no client has shown for a minute, such as one tmux-resurrect brings back after a restart.

Rename a window by double-clicking its row, or from its menu. A renamed window keeps its name: tmux stops naming it after what runs in it.

Opening a window also makes the window's pane the active one. Every client that shows that window sees the change.

## Status in tmux

When a Lys session shows tmux, its status, folder and the Files and Changes panels follow the tmux pane on screen, not the folder tmux started in.
