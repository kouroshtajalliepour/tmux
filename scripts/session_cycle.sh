#!/usr/bin/env bash
# Cycle in the same order as the scoped pins picker.
source "$(dirname "$0")/project_lib.sh"

[ -n "$3" ] && export TMUX_CLIENT="$3"
current=$(current_session "$2")

kind=branch
mapfile -t list < <("$(dirname "$0")/pins.sh" scoped-rows "$current" "$TMUX_CLIENT" | cut -f1)

n=${#list[@]}
if [ "$n" -eq 0 ]; then
  client_msg "No branches in this scope - prefix+b or prefix+B changes it"
  exit 1
fi

idx=-1
for i in "${!list[@]}"; do
  [ "${list[$i]}" = "$current" ] && idx=$i && break
done

if [ "$idx" -ge 0 ] && [ "$n" -eq 1 ]; then
  client_msg "Only $kind: $current"
  exit 0
fi

if [ "$1" = prev ]; then
  if [ "$idx" -lt 0 ]; then target=$((n - 1)); else target=$(((idx - 1 + n) % n)); fi
else
  if [ "$idx" -lt 0 ]; then target=0; else target=$(((idx + 1) % n)); fi
fi

session=${list[$target]}
label=$(session_label "$session")

if tmux has-session -t "=$session" 2>/dev/null; then
  client_switch "$session"
  client_msg "$kind $((target + 1))/$n: $label"
else
  "$(dirname "$0")/pins.sh" open "$session" "$TMUX_CLIENT" || exit 0
  client_msg "$kind $((target + 1))/$n: $label (started)"
fi
