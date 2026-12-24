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

    /// $1 old session, $2 new. Renames the session and Kero's sessions
    /// linked to it, then copies each record to the new name: the old copies
    /// stay for a restore from a save taken before the rename.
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
