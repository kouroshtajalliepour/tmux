#!/usr/bin/env bash
# The branches "app": one popup over every branch on this machine, across
# projects (see project.conf for the keys).
#   :who <h>   opens it on one person's branches, across projects, with
#              the branch's tasks/*.md in the preview
#
# Rows are grouped, each group behind a header row you can fold:
#   Others'  branches that belong to someone else, for you to check - the
#            pin's owner column (:addto, ctrl-o), else the worktree's
#            tasks/*.md assignee (see branch_owner in project_lib.sh)
#   Mine     your own working branches
#   Base     master, develop, release/*, production (by name): opened,
#            never closed
# In the who view the groups are the projects instead.
#
# Inside: enter opens (or folds a header), ctrl-t pinned <-> all,
# ctrl-g folds the group, alt-p picks a person, ctrl-o sets the owner,
# ctrl-x unpins, ctrl-d closes (branch_close.sh), ctrl-r fetches now.
#
#   open <view> [session] [client]  the popup; view: pinned | all | who:<handle>
#   rows <state>                    internal, the fzf list (reload)
#   header|fold|toggle|people|owner|preview|fetch   internal, the keys

dir="$(cd "$(dirname "$0")" && pwd)"
source "$dir/project_lib.sh"
SELF="$dir/$(basename "$0")"

# Row fields (tab-separated, only the last one is shown):
#   1 kind: header | pin | wt (worktree, not pinned) | remote
#   2 session  3 dir  4 group  5 project  6 branch  7 container  8 display
# Group ids (the header shows the name: no quote in an id, so it can sit
# in fzf's action strings)
GROUPS_ORDER="others mine base"
STALE=300

group_color() {
  case "$1" in
  others) printf '#fab387' ;;
  mine) printf '#f38ba8' ;;
  base) printf '#89b4fa' ;;
  *) printf '#cba6f7' ;;
  esac
}

group_name() {
  case "$1" in
  others) printf "Others'" ;;
  mine) printf 'Mine' ;;
  base) printf 'Base' ;;
  *) printf '%s' "$1" ;;
  esac
}
RESET=$'\e[0m'

# "#rrggbb" -> the 24-bit foreground escape
fg() {
  local h=${1#\#}
  printf '\e[38;2;%d;%d;%dm' "0x${h:0:2}" "0x${h:2:2}" "0x${h:4:2}"
}

# The group of a branch: Base by name, Others' when it has an owner.
group_of() {
  if is_base_branch "$1"; then
    printf base
  elif [ -n "$2" ]; then
    printf others
  else
    printf mine
  fi
}

# The display part of a row: project (category colour), branch, state,
# owner.
show() {
  local session=$1 project=$2 branch=$3 state=$4 owner=$5
  local tag=""
  [ -n "$owner" ] && tag="  $(fg '#fab387')@$owner$RESET"
  printf '  %s%-22s%s %-34s %s%s' "$(fg "$(category_color "$session")")" "${project:--}" "$RESET" "$branch" "$state" "$tag"
}

running_state() { printf '\e[32m● running\e[0m'; }
closed_state() { printf '\e[2m○ %s\e[0m' "$1"; }
missing_state() { printf '\e[31m✗ folder missing\e[0m'; }

# Each pinned project's container and session prefix, from its first pin
# that sits in a worktree container: "project<TAB>container<TAB>prefix".
project_containers() {
  local p row
  while IFS= read -r p; do
    row=$(awk -F'\t' -v p="$p" '$3 == p && $4 != "" { print $1 "\t" $4 }' "$PIN_FILE" | while IFS=$'\t' read -r s c; do
      if is_worktree_container "$c"; then printf '%s\t%s\n' "$c" "${s%%-*}"; break; fi
    done)
    [ -n "$row" ] && printf '%s\t%s\n' "$p" "$row"
  done < <(pinned_projects)
}

# Unsorted rows of the pinned view, each prefixed by "group<TAB>".
pinned_rows() {
  local session pdir project repo owner o branch state
  while IFS=$'\x1f' read -r session pdir project repo owner; do
    [ -z "$session" ] && continue
    o=$(branch_owner "$pdir" "$owner")
    if [ -n "$pdir" ] && [ -d "$pdir" ]; then
      branch=$(branch_of "$pdir")
    elif [ -n "$pdir" ]; then
      branch=$(basename "$pdir")
    else
      branch=$(session_label "$session")
    fi
    [ -n "$branch" ] || branch=$(session_label "$session")
    if tmux has-session -t "=$session" 2>/dev/null; then
      state=$(running_state)
    elif [ -n "$pdir" ] && [ ! -d "$pdir" ]; then
      state=$(missing_state)
    else
      state=$(closed_state "pinned, closed")
    fi
    g=$(group_of "$branch" "$o")
    printf '%s\tpin\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$g" "$session" "$pdir" "$g" "$project" "$branch" "$repo" \
      "$(show "$session" "$project" "$branch" "$state" "$o")"
  done < <(awk -F'\t' '{print $1 "\x1f" $2 "\x1f" $3 "\x1f" $4 "\x1f" $5}' "$PIN_FILE")
}

# Unsorted rows of the all view: every worktree, then the remote-only
# branches, per pinned project.
all_rows() {
  local project container prefix main wt branch session kind state owner o g
  local -A have
  while IFS=$'\t' read -r project container prefix; do
    main=$(find_main_worktree "$container") || continue
    have=()
    while IFS=$'\t' read -r wt branch; do
      [ -z "$wt" ] && continue
      [ -n "$branch" ] || branch=$(branch_of "$wt")
      have[$branch]=1
      session="${prefix}-${project}-$(basename "$wt")"
      session=${session//[.:]/_}
      owner=$(awk -F'\t' -v s="$session" '$1 == s { print $5; exit }' "$PIN_FILE")
      o=$(branch_owner "$wt" "$owner")
      kind=wt
      pinned "$session" && kind=pin
      if tmux has-session -t "=$session" 2>/dev/null; then
        state=$(printf '\e[32m● session open\e[0m')
      elif [ "$kind" = pin ]; then
        state=$(closed_state "worktree, pinned")
      else
        state=$(closed_state "worktree only")
      fi
      g=$(group_of "$branch" "$o")
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$g" "$kind" "$session" "$wt" "$g" "$project" "$branch" "$container" \
        "$(show "$session" "$project" "$branch" "$state" "$o")"
    done < <(git -C "$main" worktree list --porcelain 2>/dev/null | awk '
      /^worktree / { if (wt != "") print wt "\t" b; wt = substr($0, 10); b = "" }
      /^branch refs\/heads\// { b = substr($0, 19) }
      END { if (wt != "") print wt "\t" b }')
    while IFS= read -r branch; do
      [ -z "$branch" ] || [ "$branch" = HEAD ] || [ -n "${have[$branch]}" ] && continue
      session="${prefix}-${project}-$(basename "$branch")"
      session=${session//[.:]/_}
      g=$(group_of "$branch" "")
      printf '%s\tremote\t%s\t\t%s\t%s\t%s\t%s\t%s\n' "$g" "$session" "$g" "$project" "$branch" "$container" \
        "$(show "$session" "$project" "$branch" "$(printf '\e[34m☁ remote only\e[0m')" "")"
    done < <(git -C "$main" for-each-ref --format='%(refname:lstrip=3)' refs/remotes/origin 2>/dev/null)
  done < <(project_containers)
}

# Unsorted rows of the who view (pins.sh who), grouped by project.
who_rows() {
  local session project branch state wdir st
  while IFS=$'\x1f' read -r session project branch state wdir _; do
    [ -z "$session" ] && continue
    case "$state" in
    running) st=$(running_state) ;;
    missing) st=$(missing_state) ;;
    *) st=$(closed_state "pinned, closed") ;;
    esac
    [ -n "$branch" ] || branch=$(session_label "$session")
    printf '%s\tpin\t%s\t%s\t%s\t%s\t%s\t\t%s\n' "${project:--}" "$session" "$wdir" "${project:--}" "$project" "$branch" \
      "$(show "$session" "$project" "$branch" "$st" "")"
  done < <("$dir/pins.sh" who "$1" | tr '\t' '\037')
}

# The fzf list for state dir $1: the view's rows, sorted into their
# groups (stable, so pin order stays inside a group), a header row per
# group, and no member rows for a folded one.
rows() {
  local state=$1 view groups g n mark
  view=$(cat "$state/view")
  local tmp
  tmp=$(mktemp)
  case "$view" in
  pinned) pinned_rows > "$tmp" ;;
  all) all_rows > "$tmp" ;;
  who:*) who_rows "${view#who:}" > "$tmp" ;;
  esac
  if [[ "$view" == who:* ]]; then
    groups=$(cut -f1 "$tmp" | awk '!seen[$0]++')
  else
    groups=$(tr ' ' '\n' <<<"$GROUPS_ORDER")
  fi
  while IFS= read -r g; do
    [ -z "$g" ] && continue
    n=$(awk -F'\t' -v g="$g" '$1 == g' "$tmp" | wc -l)
    [ "$n" -eq 0 ] && continue
    if grep -qxF "$g" "$state/folded" 2>/dev/null; then mark="▸"; else mark="▾"; fi
    printf 'header\t\t\t%s\t\t\t\t%s%s %s%s \e[2m(%d)\e[0m\n' "$g" "$(fg "$(group_color "$g")")" "$mark" "$(group_name "$g")" "$RESET" "$n"
    [ "$mark" = "▸" ] && continue
    awk -F'\t' -v g="$g" '$1 == g' "$tmp" | cut -f2-
  done <<<"$groups"
  rm -f "$tmp"
}

header() {
  local view
  view=$(cat "$1/view")
  case "$view" in
  pinned) printf 'pinned branches · ctrl-t all branches' ;;
  all) printf 'all branches · ctrl-t pinned only · ctrl-r fetch' ;;
  who:*) printf "%s's branches · ctrl-t pinned" "${view#who:}" ;;
  esac
  printf '\nenter open · ctrl-g fold · alt-p people · ctrl-o owner · ctrl-x unpin · ctrl-d close'
}

# Fetches every pinned container's remote, quietly, for the all view. A
# project fetched less than $STALE seconds ago is skipped unless $1 is
# --now. The stamps live in ~/.cache/tmux-branch-views/<project>.
fetch() {
  local stamps="$HOME/.cache/tmux-branch-views" project container main stamp
  mkdir -p "$stamps"
  while IFS=$'\t' read -r project container _; do
    main=$(find_main_worktree "$container") || continue
    stamp="$stamps/${project//\//_}"
    if [ "$1" != --now ] && [ -f "$stamp" ] && [ $(($(date +%s) - $(stat -c %Y "$stamp"))) -lt "$STALE" ]; then
      continue
    fi
    touch "$stamp"
    git -C "$main" fetch --prune --quiet 2>/dev/null
  done < <(project_containers)
}

# The handles to pick from: the contacts plus every pin owner.
handles() {
  {
    cut -f1 "$CONTACTS_FILE" 2>/dev/null
    awk -F'\t' '$5 != "" { print $5 }' "$PIN_FILE"
  } | awk 'NF && !seen[$0]++'
}

case "$1" in
open)
  view=${2:-pinned}
  [ -n "$4" ] && export TMUX_CLIENT="$4"
  case "$view" in pinned|all|who:?*) ;; *) view=pinned ;; esac
  state=$(mktemp -d "${TMPDIR:-/tmp}/branch-app.XXXX")
  trap 'rm -rf "$state"' EXIT
  printf '%s' "$view" > "$state/view"
  : > "$state/folded"
  # the all view reads local refs; the fetch refreshes them for next time
  [ "$view" = all ] && setsid -f "$SELF" fetch >/dev/null 2>&1

  preview_window=hidden
  [[ "$view" == who:* ]] && preview_window=right,50%
  q=$(printf '%q' "$state")
  client=$(printf '%q' "$TMUX_CLIENT")
  reload="reload('$SELF' rows $q)+transform-header('$SELF' header $q)"
  selected=$(rows "$state" | picker_fzf " Search  " \
    --header="$(header "$state")" \
    --delimiter=$'\t' \
    --with-nth=8 \
    --no-sort \
    --bind "enter:transform:[ {1} = header ] && echo \"execute-silent('$SELF' fold $q {4})+$reload\" || echo accept" \
    --bind "ctrl-g:execute-silent('$SELF' fold $q {4})+$reload" \
    --bind "ctrl-t:execute-silent('$SELF' toggle $q)+$reload+hide-preview" \
    --bind "alt-p:execute('$SELF' people $q)+$reload+transform:grep -q '^who:' $q/view && echo show-preview || echo hide-preview" \
    --bind "ctrl-o:execute('$SELF' owner {1} {2} {3} {5} {7} $client)+$reload" \
    --bind "ctrl-x:execute-silent([ {1} = pin ] && '$dir/pins.sh' unpin {2})+$reload" \
    --bind "ctrl-d:execute([ {1} = header ] || '$dir/branch_close.sh' {3} {2} $client {1})+$reload" \
    --bind "ctrl-r:reload(grep -qx all $q/view && '$SELF' fetch --now; '$SELF' rows $q)" \
    --preview "'$SELF' preview {3}" \
    --preview-window "$preview_window")
  [ -z "$selected" ] && exit 0
  # \x1f, not tab, as the read separator: tab is IFS whitespace, so the
  # empty dir of a remote-only row would collapse and shift the rest left
  IFS=$'\x1f' read -r kind session wdir _ project branch container _ <<<"${selected//$'\t'/$'\x1f'}"
  # BRANCH_APP_DRY=<file>: write the action there instead of doing it (for testing)
  [ -n "$BRANCH_APP_DRY" ] && { printf '%s %s %s\n' "$kind" "$session" "$wdir" >>"$BRANCH_APP_DRY"; exit 0; }
  case "$kind" in
  pin)
    "$dir/pins.sh" open "$session" "$TMUX_CLIENT"
    ;;
  wt | remote)
    if [ "$kind" = remote ]; then
      main=$(find_main_worktree "$container")
      if ! wdir=$(add_branch_worktree "$main" "$container" "$branch" 2>/dev/null); then
        client_msg "Couldn't add a worktree for $branch: $container/$(basename "$branch") already exists?"
        exit 0
      fi
    fi
    # same as branch_picker.sh: build it, and pin it
    build_project_session "$wdir" "$session" "$project" "$container"
    pin_add "$session" "$wdir" "$project" "$container"
    ;;
  esac
  ;;

rows) rows "$2" ;;
header) header "$2" ;;
fetch) fetch "$2" ;;

fold)
  # fold <state> <group>: fold or unfold it
  [ -n "$3" ] || exit 0
  if grep -qxF "$3" "$2/folded"; then
    grep -vxF "$3" "$2/folded" > "$2/folded.new"
    mv "$2/folded.new" "$2/folded"
  else
    printf '%s\n' "$3" >> "$2/folded"
  fi
  ;;

toggle)
  # pinned <-> all (the who view goes back to pinned)
  if [ "$(cat "$2/view")" = pinned ]; then
    printf all > "$2/view"
    setsid -f "$SELF" fetch >/dev/null 2>&1
  else
    printf pinned > "$2/view"
  fi
  : > "$2/folded"
  ;;

people)
  # people <state>: pick a person, switch the view to their branches
  h=$(handles | picker_fzf " Person  " --header="whose branches?")
  [ -n "$h" ] || exit 0
  printf 'who:%s' "$h" > "$2/view"
  : > "$2/folded"
  ;;

owner)
  # owner <kind> <session> <dir> <project> <container> [client]: ask for
  # the handle, pin the branch if it's only a worktree, set it
  kind=$2 session=$3 wdir=$4 project=$5 container=$6
  [ -n "$7" ] && export TMUX_CLIENT="$7"
  case "$kind" in
  header) exit 0 ;;
  remote)
    printf '\n  a remote-only branch has no pin to own - open it first (enter)\n  press any key'
    read -rsn1 _
    exit 0
    ;;
  esac
  known=$(handles | tr '\n' ' ')
  printf '\n  owner of %s%s\n  empty or "me": yours\n\n  handle: ' "$(session_label "$session")" "${known:+ (known: $known)}"
  read -r handle
  [ "$kind" = wt ] && [ -n "$handle" ] && [ "$handle" != me ] && pin_add "$session" "$wdir" "$project" "$container"
  pinned "$session" && "$dir/pins.sh" addto "$session" "$handle" "$TMUX_CLIENT"
  ;;

preview)
  # preview <dir>: the branch's task file(s), if it has any
  if [ -z "$2" ] || [ ! -d "$2/tasks" ]; then
    echo "no tasks/*.md in this branch"
    exit 0
  fi
  found=""
  for f in "$2"/tasks/*.md; do
    [ -f "$f" ] || continue
    found=1
    printf '\e[1m%s\e[0m\n\n' "${f#"$2"/}"
    cat "$f"
    printf '\n'
  done
  [ -n "$found" ] || echo "no tasks/*.md in this branch"
  ;;
esac
