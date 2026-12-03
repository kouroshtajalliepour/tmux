#!/usr/bin/env bash
# tmux-resurrect post-save-layout hook ($1 = the save file just written):
# Keep Sys's pane and window layout and point client state at Sys.
# Project sessions are rebuilt on demand from the pickers and pins.
file=$(readlink -f "$1")
[ -f "$file" ] || exit 0

tmp=$(mktemp "${file}.XXXX") || exit 1
awk -F'\t' -v OFS='\t' '
  $1 == "grouped_session" { next }
  ($1 == "pane" || $1 == "window") && $2 != "Sys" { next }
  $1 == "state" { $2 = $3 = "Sys" }
  { print }
' "$file" > "$tmp" && chmod 644 "$tmp" && mv "$tmp" "$file"
