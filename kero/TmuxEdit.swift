//
//  TmuxEdit.swift
//  kero
//

import Foundation

/// Renames and reorders what the sidebar lists from tmux: sessions, and the
/// windows of Claude agents. Each change is one POSIX sh script run on the
/// machine, so tmux, the claude-panes records that reopen each Claude after
/// a restore, and the latest tmux-resurrect save change together.
nonisolated enum TmuxEdit {
    /// Shared by every script: tmux on the PATH a GUI app or a
    /// non-interactive ssh lacks, UTF-8 output, the records folder, and the
    /// save that makes the latest resurrect file match the change.
    static let prelude = #"""
        PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"; export PATH
        command -v tmux >/dev/null 2>&1 || { echo "tmux is not installed." >&2; exit 2; }
        t() { tmux -u "$@"; }
        d="$HOME/.local/state/claude-panes"
        save() {
          s="$HOME/.local/bin/tmux-resurrect-save"
          r="$HOME/.tmux/plugins/tmux-resurrect/scripts/save.sh"
          if [ -x "$s" ]; then "$s" >/dev/null 2>&1
          elif [ -x "$r" ]; then "$r" quiet >/dev/null 2>&1
          fi
        }
        """#

    /// What the scripts that add, close or move windows share. tmux
    /// renumbers windows (renumber-windows), so records follow each window
    /// by its id from a list taken before the change (`remap`); a closed
    /// agent's record is kept in claude-panes-closed for Reopen Closed Agent.
    static let windowsPrelude = prelude + "\n" + #"""
        c="$HOME/.local/state/claude-panes-closed"
        TAB=$(printf '\t')
        NL='
        '
        set -f
        IFS=$NL
        # Shared with claude-pane-rekey and claude-pane-record, so records
        # never move under each other. A lock over a minute old is stale.
        mkdir -p "$d" || exit 1
        lock="$d.lock" n=0
        until mkdir "$lock" 2>/dev/null; do
          if [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then rmdir "$lock" 2>/dev/null; continue; fi
          n=$((n + 1))
          [ $n -lt 50 ] || { echo "The Claude records are being changed by something else. Try again in a moment." >&2; exit 12; }
          sleep 0.1
        done
        # The rekey run here and by save() (tmux-resurrect-save) must not wait
        # on this script's own lock.
        export KERO_PANES_LOCKED=1
        b=$(mktemp -d) || { rmdir "$lock"; exit 1; }
        trap 'rm -rf "${b:?}"; rmdir "$lock"' EXIT
        trap 'exit 1' HUP INT TERM
        mkdir -p "$b/new"
        [ -x "$HOME/.local/bin/claude-pane-rekey" ] && "$HOME/.local/bin/claude-pane-rekey"
        user() {
          u=$1
          while :; do
            case "$u" in *-kero-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]) u=${u%-kero-????} ;; *) break ;; esac
          done
          printf '%s' "$u"
        }
        linked() { case "$2" in "$1"-kero-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]) return 0 ;; esac; return 1; }
        # Each window's id, then its user session:index. A window shows in
        # every session of its group, so Kero's linked ones are left out.
        winmap() {
          t list-windows -a -F "#{window_id}$TAB#{session_name}$TAB#{window_index}" 2>/dev/null |
            while IFS=$TAB read -r w s i; do
              [ "$(user "$s")" = "$s" ] && printf '%s\t%s:%s\n' "$w" "$s" "$i"
            done
        }
        lookup() { for l in $1; do [ "${l%%"$TAB"*}" = "$2" ] && { printf '%s' "${l#*"$TAB"}"; return; }; done; }
        # The session's own record for window $1:$2 pane $3, after taking a
        # newer one from a linked name.
        merged() {
          for f in $(ls "$d" 2>/dev/null); do
            linked "$1" "${f%%:*}" || continue
            [ "${f#*:}" = "$2.$3" ] || continue
            k="$d/$1:$2.$3"
            { [ ! -e "$k" ] || [ "$d/$f" -nt "$k" ]; } && cp -p "$d/$f" "$k"
          done
        }
        # $1 the winmap from before the change. Moves the records of each
        # window whose session or index changed; drops those of windows gone.
        remap() {
          after=$(winmap)
          for l in $1; do
            w=${l%%"$TAB"*} k=${l#*"$TAB"}
            n=$(lookup "$after" "$w")
            [ "$n" = "$k" ] && continue
            s=${k%:*} i=${k##*:}
            for f in $(ls "$d" 2>/dev/null); do
              fw=${f#*:}
              [ "${fw%%.*}" = "$i" ] && [ "${f%%:*}" = "$s" ] && merged "$s" "$i" "${fw#*.}"
            done
            for f in $(ls "$d" 2>/dev/null); do
              fw=${f#*:}
              [ "${fw%%.*}" = "$i" ] || continue
              if [ "${f%%:*}" = "$s" ]; then
                [ -n "$n" ] && cp -p "$d/$f" "$b/new/$n.${fw#*.}"
                rm -f "${d:?}/${f:?}"
              elif linked "$s" "${f%%:*}"; then rm -f "${d:?}/${f:?}"
              fi
            done
          done
          for f in $(ls "$b/new" 2>/dev/null); do
            s=${f%%:*}
            for g in $(ls "$d" 2>/dev/null); do
              linked "$s" "${g%%:*}" && [ "${g#*:}" = "${f#*:}" ] && rm -f "${d:?}/${g:?}"
            done
            mv -f "$b/new/$f" "$d/$f"
          done
        }
        # Keeps the record of each Claude in window $1 (an id) for Reopen
        # Closed Agent: the record's id and pane, then folder and title.
        archive() {
          k=$(lookup "$(winmap)" "$1")
          [ -n "$k" ] || return 0
          s=${k%:*} i=${k##*:}
          for l in $(t list-panes -t "$1" -F "#{pane_index}$TAB#{pane_current_path}$TAB#{pane_title}"); do
            p=${l%%"$TAB"*} rest=${l#*"$TAB"}
            merged "$s" "$i" "$p"
            f="$d/$s:$i.$p"
            [ -s "$f" ] || continue
            mkdir -p "$c/$s" || return 0
            printf '%s\n%s\n%s\n%s\n' "$(sed -n 1p "$f")" "$(sed -n 2p "$f")" "${rest%%"$TAB"*}" "${rest#*"$TAB"}" \
              > "$c/$s/$(date +%s)-${1#@}-$p"
          done
        }
        # Typed into a new window's shell, so the window outlives Claude and
        # the shell's own PATH finds it. $1 a session id to resume, or empty.
        claude_line() {
          l=claude
          [ -n "$1" ] && l="claude --resume $1"
          f="$HOME/.config/kero/tmux-settings"
          if [ ! -f "$f" ] || grep -qx 'remote_control=on' "$f"; then l="$l --remote-control"; fi
          printf '%s' "$l"
        }
        folder() {
          case "$1" in "~") printf '%s' "$HOME" ;; "~/"*) printf '%s' "$HOME/${1#"~/"}" ;; *) printf '%s' "$1" ;; esac
        }
        conversation() {
          set +f
          ls "$HOME"/.claude/projects/*/"$1.jsonl" >/dev/null 2>&1; r=$?
          set -f
          return $r
        }
        """#

    /// $1 session, $2 folder (empty: the session's current one). Prints
    /// the new pane as `pane=%N`.
    static let newAgentScript = windowsPrelude + "\n" + #"""
        S=$1 dir=$2 id= entry=
        """# + "\n" + openAgent

    /// $1 session, $2 an entry of `closedAgentsScript`. Resumes its Claude
    /// conversation in a new window in its folder, making the session again
    /// if it was killed. Prints `pane=%N`.
    static let reopenAgentScript = windowsPrelude + "\n" + #"""
        S=$1 entry=$2
        case "$entry" in ""|*/*|.*) echo "That closed agent is not known." >&2; exit 3 ;; esac
        [ -f "$c/$S/$entry" ] || { echo "That closed agent was already reopened or is over 30 days old." >&2; exit 3; }
        id=$(sed -n 1p "$c/$S/$entry") dir=$(sed -n 3p "$c/$S/$entry")
        [ -n "$id" ] || { echo "That closed agent has no Claude session id." >&2; exit 3; }
        [ -d "$dir" ] || dir=
        """# + "\n" + openAgent

    /// The end of newAgentScript and reopenAgentScript: S, dir, id and
    /// entry set. With an id, a session that no longer exists is made again.
    private static let openAgent = #"""
        if t has-session -t "=$S" 2>/dev/null; then
          [ -n "$dir" ] || dir=$(t display -p -t "=$S:" '#{pane_current_path}')
        elif [ -z "$id" ]; then
          echo "The tmux session $S no longer exists." >&2; exit 4
        fi
        dir=$(folder "${dir:-$HOME}")
        [ -d "$dir" ] || { echo "The folder $dir does not exist on this machine." >&2; exit 3; }
        case "$id" in *[!0-9a-fA-F-]*) echo "That is not a Claude session id." >&2; exit 3 ;; esac
        if [ -n "$id" ] && ! conversation "$id"; then
          echo "That Claude conversation is no longer on this machine." >&2; exit 3
        fi
        # Reopening an agent of a session that was killed brings the session back.
        if t has-session -t "=$S" 2>/dev/null; then
          p=$(t new-window -d -P -F '#{pane_id}' -t "=$S:" -c "$dir") || exit 1
        else
          p=$(t new-session -d -P -F '#{pane_id}' -s "$S" -c "$dir") || exit 1
          # A server this started would keep the flag for its hooks' rekeys.
          t set-environment -g -u KERO_PANES_LOCKED 2>/dev/null
        fi
        t send-keys -t "$p" -l -- "$(claude_line "$id")" && t send-keys -t "$p" Enter || exit 1
        case "$entry" in ""|*/*|.*) ;; *) rm -f "${c:?}/${S:?}/${entry:?}" ;; esac
        save || echo "saved=failed"
        echo "pane=$p"
        echo ok
        """#

    /// $1 name, $2 folder (empty: home). A new session with Claude in its
    /// first window, since the sidebar lists sessions by their agents.
    /// Prints `pane=%N`.
    static let newSessionScript = windowsPrelude + "\n" + #"""
        N=$1 dir=$(folder "$2")
        [ -n "$2" ] || dir=$HOME
        [ -d "$dir" ] || { echo "The folder $dir does not exist on this machine." >&2; exit 3; }
        t has-session -t "=$N" 2>/dev/null && { echo "A tmux session named $N already exists." >&2; exit 3; }
        p=$(t new-session -d -P -F '#{pane_id}' -s "$N" -c "$dir") || exit 1
        t set-environment -g -u KERO_PANES_LOCKED 2>/dev/null
        t send-keys -t "$p" -l -- "$(claude_line "")" && t send-keys -t "$p" Enter || exit 1
        save || echo "saved=failed"
        echo "pane=$p"
        echo ok
        """#

    /// $1 a pane in the window, $2 "1" once the user agreed to end the
    /// session with it. Exit 10 asks for that; 11 refuses to end the
    /// server's last session, which would leave nothing to save.
    static let closeWindowScript = windowsPrelude + "\n" + #"""
        P=$1 force=$2
        info=$(t display -p -t "$P" "#{window_id}$TAB#{session_name}$TAB#{session_windows}" 2>/dev/null)
        [ -n "$info" ] || { echo "That window no longer exists." >&2; exit 9; }
        w=${info%%"$TAB"*} rest=${info#*"$TAB"}
        S=$(user "${rest%%"$TAB"*}") count=${rest#*"$TAB"}
        if [ "$count" = 1 ]; then
          other=
          for s in $(t list-sessions -F '#{session_name}'); do [ "$(user "$s")" = "$S" ] || other=1; done
          [ -n "$other" ] || { echo "This is the last window of the only tmux session. Kero leaves it open so tmux-resurrect has something to save." >&2; exit 11; }
          [ "$force" = 1 ] || { echo "It is the last window of $S, so the session closes too." >&2; exit 10; }
        fi
        before=$(winmap)
        archive "$w"
        t kill-window -t "$w" || exit 1
        remap "$before"
        save || echo "saved=failed"
        echo ok
        """#

    /// $1 session. Kills it and Kero's sessions linked to it, which would
    /// otherwise keep its windows open, after keeping each agent's record.
    static let killSessionScript = windowsPrelude + "\n" + #"""
        S=$1
        t has-session -t "=$S" 2>/dev/null || { echo "The tmux session $S no longer exists." >&2; exit 4; }
        names=$(t list-sessions -F '#{session_name}')
        other=
        for s in $names; do [ "$(user "$s")" = "$S" ] || other=1; done
        [ -n "$other" ] || { echo "$S is the only tmux session. Kero leaves it open so tmux-resurrect has something to save." >&2; exit 11; }
        before=$(winmap)
        for w in $(t list-windows -t "=$S" -F '#{window_id}'); do archive "$w"; done
        for s in $names; do
          if [ "$s" = "$S" ] || linked "$S" "$s"; then t kill-session -t "=$s"; fi
        done
        remap "$before"
        save || echo "saved=failed"
        echo ok
        """#

    /// $1 a pane in the window, $2 the session to move it to, $3 "1" once
    /// the user agreed to end the window's session (exit 10 asks).
    static let moveToSessionScript = windowsPrelude + "\n" + #"""
        P=$1 B=$2 force=$3
        info=$(t display -p -t "$P" "#{window_id}$TAB#{session_name}$TAB#{session_windows}" 2>/dev/null)
        [ -n "$info" ] || { echo "That window no longer exists." >&2; exit 9; }
        w=${info%%"$TAB"*} rest=${info#*"$TAB"}
        S=$(user "${rest%%"$TAB"*}") count=${rest#*"$TAB"}
        t has-session -t "=$B" 2>/dev/null || { echo "The tmux session $B no longer exists." >&2; exit 4; }
        [ "$S" != "$B" ] || { echo ok; exit 0; }
        [ "$count" != 1 ] || [ "$force" = 1 ] || { echo "It is the last window of $S, so that session closes." >&2; exit 10; }
        before=$(winmap)
        t move-window -d -s "$w" -t "=$B:" || { echo "tmux could not move the window." >&2; exit 5; }
        remap "$before"
        save || echo "saved=failed"
        echo ok
        """#

    /// $1 a session, or empty for every session. The closed agents, the
    /// newest ten of each session, one line each: `E`, session, entry, when
    /// it closed, 1 when its conversation is still on the machine, folder,
    /// title.
    static let closedAgentsScript = prelude + "\n" + #"""
        c="$HOME/.local/state/claude-panes-closed"
        NL='
        '
        set -f
        IFS=$NL
        conversation() {
          set +f
          ls "$HOME"/.claude/projects/*/"$1.jsonl" >/dev/null 2>&1; r=$?
          set -f
          return $r
        }
        find "$c" -type f -mtime +30 -exec rm -f {} + 2>/dev/null
        [ -d "$c" ] || { echo ok; exit 0; }
        if [ -n "$1" ]; then sessions=$1; else sessions=$(ls "$c"); fi
        for S in $sessions; do
          [ -d "$c/$S" ] || continue
          for f in $(ls -t "$c/$S" | head -n 10); do
            id=$(sed -n 1p "$c/$S/$f")
            case "$id" in ""|*[!0-9a-fA-F-]*) continue ;; esac
            here=0; conversation "$id" && here=1
            printf 'E\t%s\t%s\t%s\t%s\t%s\t%s\n' "$S" "$f" "${f%%-*}" "$here" "$(sed -n 3p "$c/$S/$f")" "$(sed -n 4p "$c/$S/$f")"
          done
        done
        echo ok
        """#

    /// $1 old session, $2 new. Renames the session and Kero's sessions
    /// linked to it, then copies each record to the new name: the old copies
    /// stay for a restore from a save taken before the rename.
    static let renameSessionScript = prelude + "\n" + #"""
        old=$1 new=$2
        set -f
        NL='
        '
        names=$(t list-sessions -F '#{session_name}') || { echo "tmux is not running." >&2; exit 1; }
        IFS=$NL
        for s in $names; do
          [ "$s" = "$new" ] && { echo "A tmux session named $new already exists." >&2; exit 3; }
          case "$s" in
            "$old"-kero-[0-9a-f][0-9a-f][0-9a-f][0-9a-f])
              for o in $names; do
                [ "$o" = "$new${s#"$old"}" ] && { echo "A tmux session named $o already exists." >&2; exit 3; }
              done ;;
          esac
        done
        found=
        for s in $names; do
          case "$s" in
            "$old") t rename-session -t "=$s" -- "$new" || exit 1; found=1 ;;
            "$old"-kero-[0-9a-f][0-9a-f][0-9a-f][0-9a-f])
              t rename-session -t "=$s" -- "$new${s#"$old"}" || exit 1; found=1 ;;
          esac
        done
        [ -n "$found" ] || { echo "The tmux session $old no longer exists." >&2; exit 4; }
        # Oldest first, so the newest record for each window.pane wins.
        for f in $(ls -tr "$d" 2>/dev/null); do
          case "${f%%:*}" in
            "$old"|"$old"-kero-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]) cp -p "$d/$f" "$d/$new:${f#*:}" ;;
          esac
        done
        save || echo "saved=failed"
        echo ok
        """#

    /// $1 session, $2 the window swaps ("a b" pairs, comma-separated), $3 the
    /// moves ("old new" pairs, comma-separated). Swaps the windows, moves the
    /// records with them, and keeps each session in the group on the window
    /// it was showing. Undone if the save fails, so the save and the records
    /// never disagree.
    static let moveWindowsScript = prelude + "\n" + #"""
        S=$1 swaps=$2 moves=$3
        set -f
        NL='
        '
        TAB=$(printf '\t')
        current=$(t list-sessions -F "#{session_name}$TAB#{window_id}") || { echo "tmux is not running." >&2; exit 1; }
        linked() { case "$1" in "$S"-kero-[0-9a-f][0-9a-f][0-9a-f][0-9a-f]) return 0 ;; esac; return 1; }
        applied=
        apply() { IFS=,; for p in $1; do t swap-window -d -s "=$S:${p% *}" -t "=$S:${p#* }" || return 1; applied="$applied${applied:+,}$p"; done; }
        reverse() { r=; IFS=,; for p in $1; do r="$p${r:+,$r}"; done; printf '%s' "$r"; }
        reselect() {
          IFS=$NL
          for l in $current; do
            n=${l%%"$TAB"*}
            { [ "$n" = "$S" ] || linked "$n"; } && t select-window -t "=$n:${l#*"$TAB"}" 2>/dev/null
          done
          return 0
        }
        b=$(mktemp -d) || exit 1
        trap 'rm -rf "$b"' EXIT
        mkdir -p "$d" "$b/old" "$b/new"
        IFS=$NL
        for f in $(ls "$d" 2>/dev/null); do cp -p "$d/$f" "$b/old/$f"; done
        # Records under Kero's linked names join the session's own where
        # they are newer, before they move.
        for f in $(ls "$d" 2>/dev/null); do
          linked "${f%%:*}" || continue
          k="$d/$S:${f#*:}"
          { [ ! -e "$k" ] || [ "$d/$f" -nt "$k" ]; } && cp -p "$d/$f" "$k"
        done
        undo() {
          r=$(reverse "$applied"); apply "$r"; reselect
          IFS=$NL
          for f in $(ls "$d" 2>/dev/null); do
            case "$f" in "$S:"*|"$S"-kero-*) rm -f "$d/$f" ;; esac
          done
          for f in $(ls "$b/old" 2>/dev/null); do cp -p "$b/old/$f" "$d/$f"; done
        }
        apply "$swaps" || { undo; echo "tmux could not move the window." >&2; exit 5; }
        reselect
        IFS=$NL
        files=$(ls "$d" 2>/dev/null)
        IFS=,
        for p in $moves; do
          o=${p% *} n=${p#* }
          IFS=$NL
          for f in $files; do
            k=${f%%:*} w=${f#*:}
            [ "${w%%.*}" = "$o" ] || continue
            if [ "$k" = "$S" ]; then mv "$d/$f" "$b/new/$n.${w#*.}"; elif linked "$k"; then rm -f "$d/$f"; fi
          done
          IFS=,
        done
        IFS=$NL
        for f in $(ls "$b/new" 2>/dev/null); do mv "$b/new/$f" "$d/$S:$f"; done
        if ! save; then
          undo
          echo "The move was undone: tmux-resurrect could not save." >&2; exit 6
        fi
        echo ok
        """#

    /// $1 pane, $2 the name. Types `/rename <name>` into Claude, only while
    /// its prompt is empty and on screen: Enter on a permission prompt, a
    /// picker or a half-typed message would do something else.
    static let renameAgentScript = prelude + "\n" + #"""
        p=$1 name=$2
        mode=$(t display -p -t "$p" '#{pane_in_mode}' 2>/dev/null)
        [ -n "$mode" ] || { echo "That Claude session's tmux pane no longer exists." >&2; exit 9; }
        [ "$mode" = 0 ] || { echo "That pane is in tmux copy mode. Leave it first." >&2; exit 7; }
        # Claude draws its suggestion in an empty prompt dim (ESC[2m); typed
        # text is not dim.
        esc=$(printf '\033') nbsp=$(printf '\302\240')
        line=$(t capture-pane -p -e -t "$p" |
          LC_ALL=C sed "s/$esc\[2m[^$esc]*//g; s/$esc\[[0-9;]*m//g; s/$nbsp//g" |
          grep '^❯' | tail -n 1 | LC_ALL=C sed 's/[[:space:]]*$//')
        [ "$line" = "❯" ] || { echo "That Claude session is not at an empty prompt. Clear what is typed there, or answer what it is asking, then try again." >&2; exit 8; }
        t send-keys -t "$p" -l -- "/rename $name" || exit 1
        sleep 0.3
        t send-keys -t "$p" Enter || exit 1
        echo ok
        """#

    // MARK: Values

    /// Why `name` cannot be a tmux session name, or nil. tmux targets read
    /// `:` and `.`, records are files named after the session, and a leading
    /// `-`, `=`, `$`, `@` or `%` reads as a flag or a target prefix.
    static func sessionNameProblem(_ name: String, existing: [String]) -> String? {
        if name.isEmpty { return String(localized: "Enter a name.") }
        if name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
            || name.contains(where: { ":./".contains($0) }) {
            return String(localized: "A session name cannot contain : . / or tabs.")
        }
        if let first = name.first, "-=$@%".contains(first) {
            return String(localized: "A session name cannot start with \(String(first)).")
        }
        if TmuxAgent.isKeroSession(name) { return String(localized: "Names ending in -kero- and four letters are Kero's own.") }
        if existing.contains(name) { return String(localized: "A tmux session named \(name) already exists.") }
        return nil
    }

    /// The name as Claude's prompt takes it: one line, no control characters.
    static func agentName(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        })).trimmingCharacters(in: .whitespaces)
    }

    /// tmux reads an argument ending in `;` as the end of a command.
    static func sendable(_ name: String) -> String {
        name.hasSuffix(";") ? String(name.dropLast()) + "\\;" : name
    }

    struct Move: Equatable {
        /// Swaps of two window indices, in order.
        var swaps: [(Int, Int)]
        /// Where each window's index goes.
        var moves: [(Int, Int)]

        static func == (lhs: Move, rhs: Move) -> Bool {
            lhs.swaps.map { [$0.0, $0.1] } == rhs.swaps.map { [$0.0, $0.1] }
                && lhs.moves.map { [$0.0, $0.1] } == rhs.moves.map { [$0.0, $0.1] }
        }
    }

    /// Puts `window` where `target` is among `windows` (the agents' windows
    /// in order), shifting the ones between. Other windows keep their index.
    static func move(_ window: Int, to target: Int, among windows: [Int]) -> Move? {
        guard window != target, let from = windows.firstIndex(of: window),
              let to = windows.firstIndex(of: target) else { return nil }
        var order = windows
        order.remove(at: from)
        order.insert(window, at: to)
        var current = windows
        var swaps: [(Int, Int)] = []
        for slot in windows.indices where current[slot] != order[slot] {
            guard let other = current.firstIndex(of: order[slot]) else { return nil }
            swaps.append((windows[other], windows[slot]))
            current.swapAt(other, slot)
        }
        let moves = windows.indices.compactMap { slot in
            order[slot] == windows[slot] ? nil : (order[slot], windows[slot])
        }
        return Move(swaps: swaps, moves: moves)
    }

    static func pairs(_ list: [(Int, Int)]) -> String {
        list.map { "\($0.0) \($0.1)" }.joined(separator: ",")
    }

    /// `sh -c <script> kero <arguments>`, every part quoted.
    static func command(_ script: String, _ arguments: [String]) -> String {
        (["sh", "-c", script, "kero"] + arguments).map(RemoteCommands.quote).joined(separator: " ")
    }

    #if DEBUG
    static func runSelfCheck() {
        let down = move(2, to: 5, among: [1, 2, 3, 5])
        precondition(down?.moves.map { [$0.0, $0.1] } == [[3, 2], [5, 3], [2, 5]], "move down")
        precondition(down?.swaps.map { [$0.0, $0.1] } == [[3, 2], [5, 3]], "move down swaps")
        let up = move(5, to: 1, among: [1, 2, 5])
        precondition(up?.moves.map { [$0.0, $0.1] } == [[5, 1], [1, 2], [2, 5]], "move up")
        // Applying the swaps to the layout gives the order.
        for (window, target, windows) in [(2, 5, [1, 2, 3, 5]), (5, 1, [1, 2, 5]), (1, 9, [1, 4, 9, 12])] {
            guard let result = move(window, to: target, among: windows) else { preconditionFailure("move") }
            var layout = Dictionary(uniqueKeysWithValues: windows.map { ($0, $0) })
            for (a, b) in result.swaps { (layout[a], layout[b]) = (layout[b], layout[a]) }
            for (old, new) in result.moves { precondition(layout[new] == old, "swaps match moves") }
        }
        precondition(move(3, to: 3, among: [3]) == nil, "no move")
        precondition(sessionNameProblem("work", existing: ["cto"]) == nil, "plain name")
        precondition(sessionNameProblem("a:b", existing: []) != nil, "colon")
        precondition(sessionNameProblem("-x", existing: []) != nil, "flag")
        precondition(sessionNameProblem("x-kero-ab12", existing: []) != nil, "kero name")
        precondition(sessionNameProblem("cto", existing: ["cto"]) != nil, "taken")
        precondition(agentName(" a\nb\t ") == "ab", "agent name")
        precondition(sendable("x;") == "x\\;", "semicolon")
    }
    #endif
}
