#!/usr/bin/env bash
# Pinned-session list + self-destruct (see project.conf for the keys).
# Pins live in ~/.local/state/tmux/pinned-branches.tsv, one per line:
#   session<TAB>project_dir<TAB>project_name<TAB>repo_dir[<TAB>owner]
# (the middle three empty for non-project sessions, owner empty when the
# branch is Kourosh's own - see project_lib.sh). Pins outlive their
# sessions - project sessions aren't saved across restarts anymore - so
# opening a pin whose session is gone rebuilds it via build_project_session.
#
#   toggle [session] [client]    pin/unpin the session (the binding
#                                passes '#{session_name}' '#{client_name}')
#   pick        prefix+f picker (outside the main 4) over the pins (ctrl-x unpins the row;
#               pins whose directory is gone are pruned on open)
#   destroy [session] [client]   switch to Sys and kill the session
#                                (pins untouched)
#   open <s> [client]            switch to pin <s>, rebuilding it if
#                                needed (session_cycle.sh, last_session.sh)
#   addto <s> [handle] [client]  set pin <s>'s owner (pinning it first
#                                if needed); no handle or "me" clears it.
#                                :addto in tmux, ctrl-o in branch_app.sh
#   who <handle>                 that person's branches across every
#                                project, one per line:
#                                session project branch state dir taskfile
#                                (state: running / closed / missing)
#   hook <s> <client> <@opt> [v] :addto / :who from tmux's prompt (the
#                                aliases and hook in project.conf)
#   rows|unpin  internal, used by the picker's reload/ctrl-x

source "$(dirname "$0")/project_lib.sh"

# PIN_FILE, MAIN_SESSIONS, is_main_session, pinned and pin_add live in
# project_lib.sh (shared with session_cycle.sh and the pickers).
SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"

# the client that pressed the key, when the binding passed it (see
# client_switch in project_lib.sh)
case "$1" in
toggle|destroy|open|pick|scope-next|owner-toggle|scoped-rows) [ -n "$3" ] && export TMUX_CLIENT="$3" ;;
status) [ -n "$2" ] && export TMUX_CLIENT="$2" ;;
addto) [ -n "$4" ] && export TMUX_CLIENT="$4" ;;
esac

mkdir -p "$(dirname "$PIN_FILE")"
touch "$PIN_FILE"

# Drops pins whose project directory is gone (deleted worktree/branch)
# and whose session isn't running either - nothing left to open or
# rebuild. Pins with no directory (e.g. Sys) are kept.
prune() {
  local session dir
  # awk, not `read` with IFS=tab: tab is IFS whitespace, so read would
  # collapse empty columns and shift the rest left.
  while IFS=$'\x1f' read -r session dir; do
    [ -z "$session" ] && continue
    if [ -n "$dir" ] && [ ! -d "$dir" ] && ! tmux has-session -t "=$session" 2>/dev/null; then
      unpin "$session"
    fi
  done < <(awk -F'\t' '{print $1 "\x1f" $2}' "$PIN_FILE")
}

unpin() {
  local tmp
  tmp=$(mktemp "${PIN_FILE}.XXXX")
  awk -F'\t' -v s="$1" '$1 != s' "$PIN_FILE" > "$tmp" && mv "$tmp" "$PIN_FILE"
}

# Switches to pinned session $1, rebuilding it from its saved dirs if
# it isn't running.
open_pin() {
  local session="$1" dir project_name repo_dir
  if tmux has-session -t "=$session" 2>/dev/null; then
    client_switch "$session"
    return
  fi
  # \x1f, not tab, as the read separator: tab is IFS whitespace, so empty
  # columns (e.g. no project name) would collapse and shift the rest left.
  IFS=$'\x1f' read -r dir project_name repo_dir < <(awk -F'\t' -v s="$session" '$1 == s {print $2 "\x1f" $3 "\x1f" $4}' "$PIN_FILE")
  if [ -n "$dir" ] && [ -d "$dir" ]; then
    build_project_session "$dir" "$session" "$project_name" "$repo_dir"
  else
    client_msg "Pin '$session' isn't running and has no directory to rebuild it from"
    return 1
  fi
}

# Pins running session $1 from what build_project_session saved on it.
pin_session() {
  local session="$1" dir repo_dir project_name vi_idx
  dir=$(tmux show-option -qv -t "$session" @project_dir)
  repo_dir=$(tmux show-option -qv -t "$session" @repo_dir)
  project_name=$(tmux show-option -qv -t "$session" @display_name)
  # Sessions built before @project_dir existed: fall back to where the
  # vi window and the session itself were started.
  if [ -z "$dir" ] && vi_idx=$(project_window_index "$session" vi) && [ -n "$vi_idx" ]; then
    dir=$(tmux display-message -p -t "${session}:${vi_idx}" '#{pane_current_path}')
    repo_dir=$(tmux display-message -p -t "$session" '#{session_path}')
  fi
  pin_add "$session" "$dir" "$project_name" "$repo_dir"
}

# Sets the owner (5th column) of pin $1 to $2; empty clears it.
set_owner() {
  local tmp
  tmp=$(mktemp "${PIN_FILE}.XXXX")
  awk -F'\t' -v OFS='\t' -v s="$1" -v o="$2" '
    $1 == s { NF = 4; if (o != "") $5 = o }
    { print }' "$PIN_FILE" > "$tmp" && mv "$tmp" "$PIN_FILE"
}

# Adds handle $1 to the contacts (display name: the handle capitalized)
# unless it's there already.
contact_add() {
  mkdir -p "$(dirname "$CONTACTS_FILE")"
  touch "$CONTACTS_FILE"
  awk -F'\t' -v h="$1" '$1 == h {found = 1} END {exit !found}' "$CONTACTS_FILE" && return 0
  printf '%s\t%s\n' "$1" "${1^}" >> "$CONTACTS_FILE"
}

# "addto <session> [handle]": see the header.
addto() {
  local session="$1" handle="$2"
  [ "$handle" = me ] && handle=""
  if is_main_session "$session"; then
    client_msg "$session is a main session - it has no owner"
    return 1
  fi
  if [[ -n "$handle" && ! "$handle" =~ ^[A-Za-z0-9._-]+$ ]]; then
    client_msg "not a handle: $handle (letters, digits, . _ -)"
    return 1
  fi
  if ! pinned "$session"; then
    if ! tmux has-session -t "=$session" 2>/dev/null; then
      client_msg "No session or pin '$session'"
      return 1
    fi
    pin_session "$session"
  fi
  [ -n "$handle" ] && contact_add "$handle"
  set_owner "$session" "$handle"
  if [ -n "$handle" ]; then
    client_msg "$(session_label "$session") belongs to $handle"
  else
    client_msg "$(session_label "$session") is yours"
  fi
}

# "who <handle>": see the header. Owner per branch_owner (the pin's own
# owner, else the worktree's tasks/*.md assignee).
who() {
  local handle="$1" session dir project owner branch state task
  [ -n "$handle" ] || return 1
  while IFS=$'\x1f' read -r session dir project owner; do
    [ -z "$session" ] && continue
    [ "$(branch_owner "$dir" "$owner")" = "$handle" ] || continue
    branch=""
    [ -n "$dir" ] && [ -d "$dir" ] && branch=$(branch_of "$dir")
    if tmux has-session -t "=$session" 2>/dev/null; then
      state=running
    elif [ -n "$dir" ] && [ ! -d "$dir" ]; then
      state=missing
    else
      state=closed
    fi
    task=""
    [ -n "$dir" ] && task=$(find "$dir/tasks" -maxdepth 1 -name '*.md' 2>/dev/null | sort | head -1)
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$session" "$project" "$branch" "$state" "$dir" "$task"
  done < <(awk -F'\t' '{print $1 "\x1f" $2 "\x1f" $3 "\x1f" $5}' "$PIN_FILE")
}

scope_file="$HOME/.cache/tmux-jk-scope/$(printf '%s' "${TMUX_CLIENT:-default}" | tr -c 'A-Za-z0-9_-' '_')"
scope=$(cat "$scope_file" 2>/dev/null)
owner_file="${scope_file}.owner"
owner_mode=$(cat "$owner_file" 2>/dev/null)
if [ "$scope" = delegated ]; then
  scope=project
  [ -n "$owner_mode" ] || owner_mode=delegated
fi
case "$scope" in all) ;; *) scope=project ;; esac
case "$owner_mode" in delegated) ;; *) owner_mode=self ;; esac

rows() {
  local project=$1 filter=$2 i=0 session dir pin_project owner label marker
  while IFS=$'\x1f' read -r session dir pin_project owner; do
    if [ -z "$session" ] || is_main_session "$session"; then continue; fi
    [ -z "$project" ] || [ "$project" = "$pin_project" ] || continue
    owner=$(branch_owner "$dir" "$owner")
    [ "$filter" != delegated ] || [ -n "$owner" ] || continue
    [ "$filter" != self ] || [ -z "$owner" ] || continue
    marker=""
    if ! tmux has-session -t "=$session" 2>/dev/null; then
      [ -d "$dir" ] || continue
      marker=$' \e[2m○\e[0m'
    elif session_done "$session"; then
      marker=" *"
    fi
    label=$(session_label "$session")
    ((i+=1))
    printf '%s\t%d  %s%s%s\n' "$session" "$i" "$label" "${owner:+ (d: $owner)}" "$marker"
  done < <(awk -F'\t' '{print $1 "\x1f" $2 "\x1f" $3 "\x1f" $5}' "$PIN_FILE")
}

scope_project() {
  [ "$scope" = project ] || return 0
  awk -F'\t' -v s="$1" '$1 == s { print $3; exit }' "$PIN_FILE"
}

scoped_rows() {
  local project
  project=$(scope_project "$1")
  if [ "$scope" = project ] && [ -z "$project" ]; then return; fi
  rows "$project" "$owner_mode"
}

case "$1" in
status)
  if [ "$scope" = all ]; then range=A; else range=P; fi
  if [ "$owner_mode" = delegated ]; then person=D; else person=S; fi
  printf '#[fg=#1e1e2e,bg=#94e2d5,bold] %s #[fg=#1e1e2e,bg=#fab387,bold] %s #[default]\n' "$range" "$person"
  ;;
toggle)
  session=$(current_session "$2")
  if is_main_session "$session"; then
    client_msg "$session is a main session, it's always there - nothing to pin"
    exit 0
  fi
  if pinned "$session"; then
    unpin "$session"
    client_msg "Unpinned $session"
    exit 0
  fi
  pin_session "$session"
  client_msg "Pinned $session"
  ;;

scope-next)
  case "$scope" in
    all) scope=project; label="Same project" ;;
    project) scope=all; label="All projects" ;;
  esac
  mkdir -p "$(dirname "$scope_file")"
  printf '%s\n' "$scope" > "$scope_file"
  [ -z "$TMUX_CLIENT" ] || tmux refresh-client -S -t "$TMUX_CLIENT"
  client_msg "Branch scope: $label ($owner_mode)"
  ;;
owner-toggle)
  if [ "$owner_mode" = self ]; then owner_mode=delegated; else owner_mode=self; fi
  mkdir -p "$(dirname "$scope_file")"
  printf '%s\n' "$owner_mode" > "$owner_file"
  [ -z "$TMUX_CLIENT" ] || tmux refresh-client -S -t "$TMUX_CLIENT"
  if [ -z "$(scoped_rows "$2")" ]; then
    if [ "$scope" = project ]; then label="this project"; else label="all projects"; fi
    client_msg "No $owner_mode branches in $label"
  elif "$(dirname "$SELF")/session_cycle.sh" next "$2" "$TMUX_CLIENT"; then
    client_msg "Branch scope: $scope ($owner_mode)"
  fi
  ;;
scoped-rows) scoped_rows "$2" ;;
pick)
  prune
  if [ ! -s "$PIN_FILE" ]; then
    tmux display-message "No pinned sessions yet - prefix+a pins the current one"
    exit 0
  fi
  project=$(scope_project "$2")
  # A frontend project gets a Code / Web toggle: w in vim-keys mode (esc), or
  # ctrl-w while typing. Code goes to the branch, Web also opens its browser
  # tab on workspace 10 (alt+0), starting its dev server if needed.
  source "$(dirname "$SELF")/preview/lib.sh"
  frontend=""
  if [ -n "$project" ]; then
    while IFS= read -r s; do
      [ -n "$(port_for_session "$s")" ] && frontend=1 && break
    done < <(awk -F'\t' -v p="$project" '$3 == p { print $1 }' "$PIN_FILE")
  fi
  prompt=" Search  "
  header="$owner_mode branches${project:+ of $project}  (ctrl-x unpin)"
  mode_args=()
  if [ -n "$frontend" ]; then
    prompt=" Code  "
    header="esc: vim keys · w or ctrl-w: code / web · ctrl-x unpin"
    keys="j,k,g,G,1,2,3,4,5,6,7,8,9,w"
    toggle="transform:case \"\$FZF_PROMPT\" in *Code*NAV*) printf 'change-prompt( Web NAV  )';; *Web*NAV*) printf 'change-prompt( Code NAV  )';; *Web*) printf 'change-prompt( Code  )';; *) printf 'change-prompt( Web  )';; esac"
    finish="become(printf '%s\t%s\n' \"\$FZF_PROMPT\" {1})"
    mode_args=(
      --bind "start:unbind($keys)"
      --bind "esc:transform:case \"\$FZF_PROMPT\" in *Code*NAV*) printf 'unbind($keys)+change-prompt( Code  )';; *Web*NAV*) printf 'unbind($keys)+change-prompt( Web  )';; *Web*) printf 'rebind($keys)+change-prompt( Web NAV  )';; *) printf 'rebind($keys)+change-prompt( Code NAV  )';; esac"
      --bind "w:$toggle"
      --bind "ctrl-w:$toggle"
      --bind "enter:$finish"
    )
    for n in 1 2 3 4 5 6 7 8 9; do
      mode_args+=(--bind "$n:pos($n)+$finish")
    done
  fi

  reload=$(printf '%q ' "$SELF" scoped-rows "$2" "$3")
  selected_line=$(scoped_rows "$2" | picker_fzf "$prompt" \
    --header="$header" --delimiter=$'\t' --with-nth=2 \
    --bind "ctrl-x:execute-silent('$SELF' unpin {1})+reload($reload)" \
    "${mode_args[@]}")
  [ -z "$selected_line" ] && exit 0

  mode=code
  if [ -n "$frontend" ]; then
    case "${selected_line%%$'\t'*}" in *Web*) mode=web ;; esac
    session=${selected_line#*$'\t'}
  else
    session=${selected_line%%$'\t'*}
  fi
  [ -z "$session" ] && exit 0
  # PINS_DRY=<file>: write the action there instead of doing it (for testing)
  [ -n "$PINS_DRY" ] && { echo "$mode $session" >>"$PINS_DRY"; exit 0; }

  open_pin "$session" || exit 0
  if [ "$mode" = web ]; then
    if [ -z "$(port_for_session "$session")" ]; then
      client_msg "$(session_label "$session") has no localhost registered"
      exit 0
    fi
    PREVIEW_GOTO=1 setsid -f "$(dirname "$SELF")/preview.sh" "$session" "" "$TMUX_CLIENT" >/dev/null 2>&1
  fi
  ;;

destroy)
  session=$(current_session "$2")
  if is_main_session "$session"; then
    client_msg "$session is a main session - not destroying it"
    exit 0
  fi
  tmux has-session -t =Sys 2>/dev/null || "$HOME/.config/tmux/bootstrap_sys.sh" --force
  client_switch Sys
  tmux kill-session -t "=$session"
  ;;

rows) rows "$2" ;;
unpin) unpin "$2" ;;
open) open_pin "$2" ;;
addto) addto "$2" "$3" ;;
who) who "$2" ;;
hook)
  # hook <session> <client> <@option> [value]
  [ -n "$3" ] && export TMUX_CLIENT="$3"
  case "$4" in
  @delegate)
    if [ "$5" = unset ]; then
      # An explicit self owner also overrides a task-file assignee.
      if pinned "$2"; then set_owner "$2" me; fi
      client_msg "Delegation cleared"
    else
      addto "$2" "$5"
    fi
    ;;
  @addto) addto "$2" "$5" ;;
  @who)
    view=pinned
    [ -n "$5" ] && view="who:$5"
    picker_popup Branches "$TMUX_CLIENT" "$(dirname "$SELF")/branch_app.sh" open "$view" "$2" "$TMUX_CLIENT"
    ;;
  esac
  ;;
esac
