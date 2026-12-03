#!/usr/bin/env bash
# Shared helpers for the project-session scripts (sourced, not run directly).
source "$(dirname "${BASH_SOURCE[0]}")/fzf_common.sh"

# Key bindings pass the client that pressed the key ('#{client_name}')
# and scripts export it as TMUX_CLIENT. A script started by run-shell has
# no client of its own, so a bare switch-client / display-message (or
# display-message -p '#S') makes tmux guess one - with the main terminal
# and the alt+` drop-down both attached it can pick the wrong one (that's
# how prefix+a once unpinned a different session). These two aim at
# TMUX_CLIENT when it's set and behave as before otherwise.
client_switch() {
  tmux switch-client ${TMUX_CLIENT:+-c "$TMUX_CLIENT"} -t "=$1"
}

client_msg() {
  tmux display-message ${TMUX_CLIENT:+-c "$TMUX_CLIENT"} "$1"
}

# The session the key was pressed in: $1 if the binding passed it
# ('#{session_name}'), else tmux's own guess.
current_session() {
  if [ -n "$1" ]; then printf '%s\n' "$1"; else tmux display-message -p '#S'; fi
}

# Prints the window index in session $1 whose name is exactly $2, or
# nothing if there isn't one.
project_window_index() {
  tmux list-windows -t "$1" -F '#{window_index} #{window_name}' 2>/dev/null \
    | awk -v n="$2" '$2 == n {print $1; exit}'
}

# True if $1 is a "worktree container": a project folder whose branches
# each live in their own subdirectory, api-generator-system style,
# rather than one shared working tree.
#
# Shape alone can't tell this apart from "a plain folder that happens to
# have exactly one git-repo child" (e.g. ~/Documents/repos/packages itself,
# sitting right next to vue-kit) - both look identical when there's only
# one branch/checkout so far. So this is true only when EITHER:
#   - a child's .git is a FILE (unambiguous - that's a real linked
#     worktree, e.g. api-generator-system's class-api/docs/...), or
#   - $dir/.worktree-root exists (the explicit marker convert_to_
#     worktree_container and pclone both leave behind, for the common
#     case of a container that's only grown its first branch so far and
#     has no linked worktrees yet to prove it structurally).
is_worktree_container() {
  local dir="$1" child
  [ -e "$dir/.git" ] && return 1
  [ -e "$dir/.worktree-root" ] && return 0
  for child in "$dir"/*/; do
    [ -f "${child}.git" ] && return 0
  done
  return 1
}

# Prints the one child of a worktree container whose .git is a real
# directory (the main checkout - every linked worktree's .git is a text
# file pointing back at this one). Git commands for the container
# (fetch, worktree add, branch listing) run against this directory.
find_main_worktree() {
  local container="$1" child
  for child in "$container"/*/; do
    [ -d "${child}.git" ] && { printf '%s\n' "${child%/}"; return 0; }
  done
  return 1
}

# Resolves the CURRENT tmux session's project context - used by
# branch_picker.sh, which only makes sense inside a Packages/live-
# websites session. Prints "container\tproject_name\tmain_dir\tprefix"
# on success; on failure, shows why via tmux display-message and
# returns 1 - callers should just `|| exit 0` on this. $1 (optional):
# the session to use instead of tmux's guess (see current_session).
resolve_current_project() {
  local session vi_idx dir container project_name main_dir session_prefix
  session=$(current_session "$1")

  if ! is_code_session "$session"; then
    client_msg "Only works in a code session (Packages/Live/Infra/Training)"
    return 1
  fi

  vi_idx=$(project_window_index "$session" vi)
  if [ -z "$vi_idx" ]; then
    client_msg "Not a project session (needs a vi window)"
    return 1
  fi

  dir=$(tmux display-message -p -t "${session}:${vi_idx}" '#{pane_current_path}')
  container=$(dirname "$dir")

  if ! is_worktree_container "$container"; then
    client_msg "Not a worktree-container project"
    return 1
  fi

  # the session's own project name first: Training's include the person
  # ("Tarokh-Bostani-mavida-recreation"), which the folder name doesn't
  project_name=$(tmux show-option -qv -t "$session" @display_name)
  [ -n "$project_name" ] || project_name=$(basename "$container")
  main_dir=$(find_main_worktree "$container")
  session_prefix=${session%%-*}

  printf '%s\t%s\t%s\t%s\n' "$container" "$project_name" "$main_dir" "$session_prefix"
}

# True if any window of session $1 has activity_monitor.sh's @done flag
# (it was busy, then went still while you weren't looking at it).
session_done() {
  tmux list-windows -t "=$1" -F '#{@done}' 2>/dev/null | grep -q 1
}

# Builds (if it doesn't already exist) the standard project window layout
# - 0:repo 7:vi 8:tr 9:ai - in $1, as session $2, and switches to it.
# $3 is the project name (unused now that ai doesn't auto-launch, kept
# for callers/future use). $4 is repo_dir: window 0 ("repo") sits there
# instead of $1, since for a worktree branch that's the container/project
# root, not the specific branch's own worktree directory - defaults to
# $1 when not given (plain non-git dirs have no such distinction).
# Window 9 ("ai") is just an idle shell - it used to auto-launch a claude
# session here, but every caller of this function now is a Packages/
# Live/Infra/Training session, where that's unwanted noise.
# Repo name for branch dir $1: the worktree container's name if $1 is one
# of its branches (".../tmux/master" -> "tmux"), else $1's own name. Used
# for @display_name (the status bar's left pill) when a caller - e.g. an
# old pin saved without a project name - doesn't pass one.
project_display_name() {
  local parent
  parent=$(dirname "$1")
  if is_worktree_container "$parent"; then basename "$parent"; else basename "$1"; fi
}

build_project_session() {
  local dir="$1" session="$2" project_name="${3:-$(project_display_name "$1")}" repo_dir="${4:-$1}"
  # tmux reads "." and ":" in a target as window/pane ("release-0.1.0" -> pane "1.0"), so a
  # session named with them can't be switched to: use "_" like branch_picker.sh does
  session=${session//[.:]/_}
  local created=""

  tmux has-session -t "=$session" 2>/dev/null
  # shellcheck disable=SC2181 # the has-session call above is the condition; checking inline would obscure it
  if [ $? != 0 ]; then
    created=1
    tmux new-session -d -s "$session" -n repo -c "$repo_dir"
    tmux set-option -t "$session" renumber-windows off
    tmux new-window -t "${session}:7" -n vi -c "$dir"
    tmux new-window -t "${session}:8" -n tr -c "$dir"
    tmux new-window -t "${session}:9" -n ai -c "$dir"
    tmux select-window -t "${session}:7"
  fi

  # Left side of the status bar shows this instead of the raw session
  # name ("j-api-generator-system-develop") - just the project name, no
  # prefix, no branch (the branch already shows on the right via
  # git_status.sh, no need to repeat it on the left too).
  if [ -n "$project_name" ]; then
    tmux set-option -t "$session" @display_name "$project_name"
  fi

  # Everything needed to rebuild this exact session later - pins.sh
  # stores these when you pin it, so a pinned session that's since been
  # killed (or never restored after a restart) can be rebuilt on demand.
  tmux set-option -t "$session" @project_dir "$dir"
  tmux set-option -t "$session" @repo_dir "$repo_dir"

  client_switch "$session"

  # A brand-new session holding a Vue app gets asked once for its bios.
  # A rebuilt pin was already asked.
  if [ -n "$created" ] && ! pinned "$session"; then
    "$HOME/.config/tmux/scripts/session_bios.sh" ask "$session" "$dir"
  fi

  # Remember this as the last-visited session for its category (j, or
  # l/lr both collapse to "l"), so prefix+j/l can jump straight back
  # here next time instead of opening the picker - see jump_last.sh.
  local category="${session%%-*}"
  [ "$category" = "lr" ] && category="l"
  mkdir -p "$HOME/.cache/tmux-last-session"
  printf '%s' "$session" > "$HOME/.cache/tmux-last-session/$category"

  # Also remember which PROJECT that was (not just the session name) -
  # jump_last.sh needs this directly, since session names can't be split
  # back into project_name/branch_dir unambiguously (either can contain
  # hyphens).
  if [ -n "$project_name" ]; then
    mkdir -p "$HOME/.cache/tmux-last-session-project"
    printf '%s' "$project_name" > "$HOME/.cache/tmux-last-session-project/$category"
  fi

  # Remember this as the last branch worked on for THIS project (keyed
  # by project name, e.g. api-generator-system, mavidahome-backend) -
  # lets the main picker collapse a multi-branch project down to one
  # row that reopens wherever you left off, instead of listing every
  # branch (that's prefix+k/l's job now).
  if [ -n "$project_name" ]; then
    mkdir -p "$HOME/.cache/tmux-last-branch"
    printf '%s' "$dir" > "$HOME/.cache/tmux-last-branch/$project_name"
  fi
}

# Adds a worktree for branch $3 of the repo whose main checkout is $1,
# at $2/<last part of the branch> (feature/ui-forms -> $2/ui-forms), the
# folder layout every container uses. A local branch is checked out as
# is, otherwise a local one tracking origin/<branch> is created. Prints
# the new worktree's path; fails without touching anything if that
# folder already exists (two branches ending in the same name).
add_branch_worktree() {
  local main_dir="$1" container="$2" branch="$3" wt
  wt="$container/$(basename "$branch")"
  [ -e "$wt" ] && return 1
  if git -C "$main_dir" show-ref --verify --quiet "refs/heads/$branch"; then
    git -C "$main_dir" worktree add --quiet "$wt" "$branch" >&2 || return 1
  else
    git -C "$main_dir" worktree add --quiet "$wt" -b "$branch" --track "origin/$branch" >&2 || return 1
  fi
  printf '%s\n' "$wt"
}

# One-time conversion of a plain single-checkout repo at $1 into a
# worktree container: the currently checked-out branch's entire contents
# (including .git, uncommitted/untracked files and all - nothing is
# cloned fresh, just moved) go into $1/<branch-dir>/, leaving $1 itself
# as the now-empty container. Then fetches every remote branch and adds
# a worktree for any that doesn't already have one, so the picker list
# is complete from the first open, not just whatever branch you happened
# to be on. Prints the branch directory name you were already on (the
# one the caller should actually open right now).
convert_to_worktree_container() {
  local dir="$1" branch branch_dir tmp main_dir remote_branch other_branch

  branch=$(git -C "$dir" symbolic-ref --short HEAD 2>/dev/null)
  [ -z "$branch" ] && branch=$(git -C "$dir" rev-parse --short HEAD 2>/dev/null)
  branch_dir=$(basename "$branch")

  tmp="${dir}.pclone-tmp.$$"
  mv "$dir" "$tmp"
  mkdir "$dir"
  mv "$tmp" "$dir/$branch_dir"
  touch "$dir/.worktree-root"

  main_dir="$dir/$branch_dir"
  git -C "$main_dir" fetch --quiet --all 2>/dev/null

  while IFS= read -r remote_branch; do
    [ -z "$remote_branch" ] && continue
    other_branch="$remote_branch"
    [ "$other_branch" = "$branch" ] && continue
    [ -d "$dir/$(basename "$other_branch")" ] && continue
    add_branch_worktree "$main_dir" "$dir" "$other_branch" >/dev/null
  done < <(git -C "$main_dir" branch -r --format='%(refname:short)' 2>/dev/null | grep '^origin/' | sed 's#^origin/##')

  tmux display-message "Converted $(basename "$dir") to worktree layout (branch: ${branch})"
  printf '%s\n' "$branch_dir"
}

# Code sessions, by session-name prefix (the picker that builds them):
#   j-   Packages        ~/Documents/repos/packages
#   l-   Live            ~/Documents/repos/live (lr- one wrapper folder down,
#                        e.g. mavidahome.com/<repo>)
#   i-   Infra           ~/Documents/repos/infra
#   t-   Training        ~/Documents/repos/training/<Person>/<repo>
is_code_session() {
  case "$1" in j-*|l-*|lr-*|i-*|t-*) return 0 ;; esac
  return 1
}

# A code session's label without its category prefix ("j-tmux-master" ->
# "tmux-master"); anything else unchanged.
session_label() {
  if is_code_session "$1"; then printf '%s\n' "${1#*-}"; else printf '%s\n' "$1"; fi
}

# The 4 hand-maintained sessions (see bootstrap_sys.sh). prefix+j/k
# cycles these when you're in one of them (session_cycle.sh), and they're
# never auto-killed by pins.sh destroy.
MAIN_SESSIONS="Sys Infra Media Todos"

is_main_session() {
  case " $MAIN_SESSIONS " in *" $1 "*) return 0 ;; esac
  return 1
}

# Pinned sessions (pins.sh, prefix+f/a). One per line:
#   session<TAB>project_dir<TAB>project_name<TAB>repo_dir[<TAB>owner]
# owner (optional, :addto / ctrl-o in branch_app.sh): the handle of the
# person the branch belongs to (it's there for Kourosh to check); empty
# means it's his. Every reader picks its columns by number, so rows
# without it stay valid.
PIN_FILE="$HOME/.local/state/tmux/pinned-branches.tsv"

# People, one handle per line, an optional display name after a tab:
#   tarokh<TAB>Tarokh
# Names only - nothing else about anyone lives in tmux.
# Used by scripts that source this file.
# shellcheck disable=SC2034
CONTACTS_FILE="$HOME/.local/state/tmux/contacts.tsv"

# The branches that are never closed (branch_close.sh) and form the
# "Base" group of branch_app.sh: worked out from the name, never stored.
is_base_branch() {
  case "$1" in master|develop|production|release/*) return 0 ;; esac
  return 1
}

# The category accent of session $1 (the colour of its picker's popup
# border in project.conf): Packages mauve, Live green, Infra teal,
# Training yellow; anything else plain text.
category_color() {
  case "$1" in
  j-*) printf '#cba6f7' ;;
  l-*|lr-*) printf '#a6e3a1' ;;
  i-*) printf '#94e2d5' ;;
  t-*) printf '#f9e2af' ;;
  *) printf '#cdd6f4' ;;
  esac
}

# The owner of branch dir $1 with pin owner $2: $2 if set, else the
# assignee: of the worktree's tasks/*.md (Jarvis's task files). The
# assignees claude / kourosh / me count as his (Claude's tasks are work
# done for him), and so print nothing.
branch_owner() {
  local owner="$2"
  if [ -z "$owner" ] && [ -n "$1" ] && [ -d "$1/tasks" ]; then
    owner=$(awk '/^assignee:/ { sub(/^assignee:[ \t]*/, ""); print; exit }' "$1"/tasks/*.md 2>/dev/null)
  fi
  case "$owner" in ""|me|claude|kourosh) return 0 ;; esac
  printf '%s\n' "$owner"
}

# The current branch of checkout $1 (short sha when detached).
branch_of() {
  git -C "$1" symbolic-ref --short HEAD 2>/dev/null || git -C "$1" rev-parse --short HEAD 2>/dev/null
}

# The pinned projects, in pin order, one per line.
pinned_projects() {
  awk -F'\t' '$3 != "" && !seen[$3]++ { print $3 }' "$PIN_FILE" 2>/dev/null
}

# The branch of project $1 to land on: its most recently used running
# session, otherwise its first pin.
project_last_branch() {
  local pins last
  pins=$(awk -F'\t' -v p="$1" '$3 == p { print $1 }' "$PIN_FILE")
  last=$(awk 'NR == FNR { w[$1]; next } ($1 in w) { print $1; exit }' \
    <(printf '%s\n' "$pins") \
    <(tmux list-sessions -F '#{session_name} #{session_last_attached}' 2>/dev/null | sort -k2,2nr))
  printf '%s\n' "${last:-$(sed -n 1p <<<"$pins")}"
}

pinned() {
  [ -f "$PIN_FILE" ] || return 1
  awk -F'\t' -v s="$1" '$1 == s {found = 1} END {exit !found}' "$PIN_FILE"
}

# Prints the first pin that can be opened: not one of the main 4, and
# either running or with its directory still there to rebuild from (the
# same filter session_cycle.sh uses). Fails if there's none.
first_pin() {
  [ -f "$PIN_FILE" ] || return 1
  local s dir
  while IFS=$'\x1f' read -r s dir; do
    [ -z "$s" ] && continue
    is_main_session "$s" && continue
    if tmux has-session -t "=$s" 2>/dev/null || { [ -n "$dir" ] && [ -d "$dir" ]; }; then
      printf '%s\n' "$s"
      return 0
    fi
  done < <(awk -F'\t' '{print $1 "\x1f" $2}' "$PIN_FILE")
  return 1
}

# Pins session $1 (dir $2, project name $3, repo dir $4, owner $5 -
# optional) unless it's already pinned. Same "." / ":" -> "_" rule as build_project_session,
# so the pin names the session tmux actually has. The pickers
# (tmux-sessionizer, branch_picker.sh) call this right after building a
# session, so anything opened through prefix+m k/l or prefix+K/L is
# pinned automatically.
pin_add() {
  local session="${1//[.:]/_}"
  mkdir -p "$(dirname "$PIN_FILE")"
  touch "$PIN_FILE"
  pinned "$session" && return 0
  if [ -n "$5" ]; then
    printf '%s\t%s\t%s\t%s\t%s\n' "$session" "$2" "$3" "$4" "$5" >> "$PIN_FILE"
  else
    printf '%s\t%s\t%s\t%s\n' "$session" "$2" "$3" "$4" >> "$PIN_FILE"
  fi
}
