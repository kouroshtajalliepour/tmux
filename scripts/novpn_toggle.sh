#!/usr/bin/env bash
# Per-session VPN / direct toggle. Everything normally goes through v2rayA's
# tun0; a "direct" session starts its panes inside the user slice
# novpn.slice, whose packets /usr/local/bin/novpn (root, not ours to run)
# marks and routes straight out of the laptop's own uplink.
#
# A direct session has the session option @novpn=1 and a default-command
# that wraps the shell in `systemd-run --user --scope --slice=novpn.slice`,
# so every new window and pane starts direct. The status bar shows a red
# "direct" for it (conf/theme.conf). Direct sessions are listed one per line
# in ~/.local/state/tmux/novpn-sessions, so a session rebuilt under the same
# name (pins, resurrect, build_project_session) comes back direct.
#
#   set <session> on|off|toggle [client] [pane]   prefix+V (toggle); then a
#                         menu for the pane the key was pressed in
#   hook <session> <pane> c=<client> @novpn_request [on|off|toggle]
#                         :novpn on|off|toggle, through the alias and
#                         after-set-option hook in conf/project.conf
#                         (c= keeps the client's place when it's empty)
#   restore <session>     session-created hook: re-apply a listed session
#   pane respawn|move <pane> [client]
#                         respawn: restart the pane's shell, idle shells only
#                         move: move the pane's process tree into (or out of)
#                         the slice, through a transient systemd scope
#   check                 print whether the bypass is ready (exit 1 if not)
#
# It refuses to turn a session direct when `novpn status` shows the rule,
# table 110 or the slice missing: a session never says "direct" while its
# packets go through the VPN. It never runs novpn on/off, nft or ip itself.

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
NOVPN_BIN=${NOVPN_BIN:-/usr/local/bin/novpn}
STATE=${NOVPN_STATE:-$HOME/.local/state/tmux/novpn-sessions}
SLICE=novpn.slice

msg() {
  tmux display-message ${CLIENT:+-c "$CLIENT"} -d 5000 "novpn: $*" 2>/dev/null || echo "novpn: $*" >&2
}

# The shell, wrapped so it starts in the slice. No fallback to the bare
# shell: if systemd-run fails the pane dies where you can see it, rather
# than quietly using the VPN.
wrapper() {
  printf 'systemd-run --user --scope --slice=%s --quiet %q' "$SLICE" "$(tmux show-option -gv default-shell)"
}

# Sets REASON and returns 1 unless novpn's rule, table and slice are all up.
# (Whether the nft table is loaded only shows to root.)
ready() {
  local out
  REASON=""
  if ! out=$("$NOVPN_BIN" status 2>&1); then
    REASON="'novpn status' failed: ${out//$'\n'/ }"
    return 1
  fi
  grep -q '^rule: *on' <<<"$out" || REASON+="the fwmark rule is off; "
  grep -q '^table: *default via' <<<"$out" || REASON+="table 110 has no route; "
  grep -q '^slice: .*(alive)' <<<"$out" || REASON+="novpn.slice is missing; "
  REASON=${REASON%; }
  [ -z "$REASON" ]
}

state_has() { [ -f "$STATE" ] && grep -qxF -- "$1" "$STATE"; }
state_add() {
  mkdir -p "$(dirname "$STATE")"
  state_has "$1" || printf '%s\n' "$1" >>"$STATE"
}
state_remove() {
  [ -f "$STATE" ] || return 0
  local tmp
  tmp=$(mktemp "$STATE.XXXX")
  grep -vxF -- "$1" "$STATE" >"$tmp"
  mv "$tmp" "$STATE"
}

is_direct() { [ "$(tmux show-option -qv -t "$1" @novpn)" = 1 ]; }
pid_in_slice() { grep -q "/$SLICE/" "/proc/$1/cgroup" 2>/dev/null; }

# $1 and all its descendants, one per line
tree() {
  local p c
  printf '%s\n' "$1"
  for p in /proc/"$1"/task/*/children; do
    for c in $(cat "$p" 2>/dev/null); do tree "$c"; done
  done
}

# tmux can report the wrapper's PID while the interactive shell is its child.
pane_in_slice() {
  local pid
  while read -r pid; do
    pid_in_slice "$pid" && return 0
  done < <(tree "$1")
  return 1
}

# Allow an idle shell, including one launched under the direct-mode wrapper.
idle_shell() {
  local pid cmd shell shell_path
  local -a pids launch
  read -r pid cmd < <(tmux display-message -p -t "$1" '#{pane_pid} #{pane_current_command}')
  shell_path=$(tmux show-option -gv default-shell)
  shell=$(basename "$shell_path")
  [ "$cmd" = "$shell" ] || return 1
  mapfile -t pids < <(tree "$pid")
  [ "${#pids[@]}" -eq 1 ] && return 0
  [ "${#pids[@]}" -eq 2 ] || return 1
  [ "$(cat "/proc/${pids[1]}/comm" 2>/dev/null)" = "$shell" ] || return 1
  mapfile -d '' -t launch <"/proc/$pid/cmdline" || return 1
  [ "${#launch[@]}" -eq 3 ] && [ "${launch[1]}" = -c ] || return 1
  if [ "${launch[2]}" = "$(wrapper)" ]; then
    pid_in_slice "${pids[1]}"
  else
    # Older VPN respawns ran the bare shell as a shell command.
    [ "${launch[2]}" = "$(printf '%q' "$shell_path")" ]
  fi
}

# Applies the session's mode: on/off.
apply() {
  local session=$1 mode=$2
  if [ "$mode" = on ]; then
    if ! ready; then
      msg "refused, $session stays on the VPN: $REASON"
      return 1
    fi
    tmux set-option -t "$session" @novpn 1
    tmux set-option -t "$session" default-command "$(wrapper)"
    state_add "$session"
  else
    tmux set-option -u -t "$session" @novpn
    tmux set-option -u -t "$session" default-command
    state_remove "$session"
  fi
}

# Offers to bring the pane the key was pressed in to the session's mode.
offer_pane() {
  local session=$1 pane=$2 pid want
  [ -n "$pane" ] && [ -n "$CLIENT" ] || return 0
  pid=$(tmux display-message -p -t "$pane" '#{pane_pid}') || return 0
  is_direct "$session" && want=direct || want=VPN
  if [ "$want" = direct ] && pane_in_slice "$pid"; then return 0; fi
  if [ "$want" = VPN ] && ! pane_in_slice "$pid"; then return 0; fi
  tmux display-menu -c "$CLIENT" -t "$pane" -T "#[align=centre] this pane -> $want " \
    "respawn it (idle shell only)" r "run-shell -b \"'$SELF' pane respawn $pane '$CLIENT'\"" \
    "move what runs in it" m "run-shell -b \"'$SELF' pane move $pane '$CLIENT'\"" \
    "" \
    "leave it as it is" q ""
}

pane_respawn() {
  local pane=$1 session path
  session=$(tmux display-message -p -t "$pane" '#{session_name}')
  if ! idle_shell "$pane"; then
    msg "not respawning $pane: something is running in it (try 'move')"
    return 1
  fi
  path=$(tmux display-message -p -t "$pane" '#{pane_current_path}')
  if is_direct "$session"; then
    ready || { msg "refused: $REASON"; return 1; }
    tmux respawn-pane -k -t "$pane" -c "$path" "$(wrapper)"
  else
    tmux respawn-pane -k -t "$pane" -c "$path" "$(tmux show-option -gv default-shell)" -l
  fi
}

# Moves the pane's process tree into a new transient scope: in novpn.slice
# for a direct session, in the user manager's default slice otherwise.
# (AttachProcessesToUnit would be the obvious call, but the user manager
# refuses it for non-delegated units; StartTransientUnit with PIDs= works
# without root, the same way systemd-run --scope does it.) Already-open
# connections keep the route they had.
pane_move() {
  local pane=$1 session pid pids n unit props i err direct=0
  session=$(tmux display-message -p -t "$pane" '#{session_name}')
  pid=$(tmux display-message -p -t "$pane" '#{pane_pid}')
  mapfile -t pids < <(tree "$pid")
  n=${#pids[@]}
  if is_direct "$session"; then
    direct=1
    ready || { msg "refused: $REASON"; return 1; }
    unit="novpn-tmux-$pid-$(date +%s).scope"
    props=(3 Slice s "$SLICE" Description s "tmux pane $pane, direct" PIDs au "$n" "${pids[@]}")
  else
    unit="vpn-tmux-$pid-$(date +%s).scope"
    props=(2 Description s "tmux pane $pane, back on the VPN" PIDs au "$n" "${pids[@]}")
  fi
  if ! err=$(busctl --user call org.freedesktop.systemd1 /org/freedesktop/systemd1 \
    org.freedesktop.systemd1.Manager StartTransientUnit 'ssa(sv)a(sa(sv))' \
    "$unit" fail "${props[@]}" 0 2>&1 >/dev/null); then
    msg "move failed: ${err//$'\n'/ }"
    return 1
  fi
  # the job is asynchronous: wait for the move to show in /proc
  for i in $(seq 20); do
    if [ "$direct" -eq 1 ]; then
      pane_in_slice "$pid" && break
    else
      pane_in_slice "$pid" || break
    fi
    sleep 0.1
  done
  if [ "$direct" -eq 1 ]; then
    if ! pane_in_slice "$pid"; then
      msg "move didn't take: $pane is still on the VPN"
      return 1
    fi
  elif pane_in_slice "$pid"; then
    msg "move didn't take: $pane still has processes in $SLICE"
    return 1
  fi
  msg "moved $n process(es) of $pane to $unit"
}

restore() {
  local session=$1 pane pid
  state_has "$session" || return 0
  apply "$session" on || return 1
  # The first window was created before this hook ran: bring its fresh,
  # idle shells into the slice.
  while read -r pane pid; do
    pane_in_slice "$pid" && continue
    idle_shell "$pane" && tmux respawn-pane -k -t "$pane" "$(wrapper)"
  done < <(tmux list-panes -s -t "$session" -F '#{pane_id} #{pane_pid}')
}

toggle_to() {
  local session=$1 mode=$2
  case "$mode" in
  toggle) is_direct "$session" && mode=off || mode=on ;;
  on | off) ;;
  *)
    msg "usage: :novpn on|off|toggle"
    return 1
    ;;
  esac
  apply "$session" "$mode" || return 1
  if [ "$mode" = on ]; then
    msg "$session is direct: new panes skip the VPN"
  else
    msg "$session is back on the VPN"
  fi
}

case "$1" in
set)
  # set <session> on|off|toggle [client] [pane]
  CLIENT=$4
  toggle_to "$2" "$3" && offer_pane "$2" "$5"
  ;;
hook)
  # hook <session> <pane> c=<client> @novpn_request [mode]
  CLIENT=${4#c=}
  [ -n "$6" ] || exit 0
  toggle_to "$2" "$6" && offer_pane "$2" "$3"
  ;;
restore) restore "$2" ;;
pane)
  CLIENT=$4
  case "$2" in
  respawn) pane_respawn "$3" ;;
  move) pane_move "$3" ;;
  esac
  ;;
check)
  if ready; then echo "ready"; else echo "not ready: $REASON"; exit 1; fi
  ;;
*)
  echo "usage: $(basename "$0") set|hook|restore|pane|check ..." >&2
  exit 2
  ;;
esac
