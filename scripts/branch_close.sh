#!/usr/bin/env bash
# Closes a branch you're done with: ctrl-d in branch_app.sh.
#   branch_close.sh <dir> <session> [client] [kind]
# dir: the branch's worktree (may be empty or gone for an old pin),
# session: its session name, whether it's running, pinned or neither,
# kind: "remote" for a branch with nothing local (always refused).
#
# Close means, in this order:
#   1. every client on the session goes to Sys, then the session is killed
#   2. git worktree remove (never --force) - if git refuses, stop there:
#      the pin stays, so the branch is still in the list
#   3. unpin it, drop its bios row (session_bios.sh)
#   4. merged only: git branch -d (never -D) and its claude history in
#      ~/.claude/projects/<path-key>
#   5. its ~/.cache/tmux-* entries
# Never pushes, never touches a remote branch.
#
# Refused, before anything happens: the main 4, a base branch (master,
# develop, release/*, production - is_base_branch), the main checkout
# (the folder that holds the real .git), a folder that isn't a git
# worktree, uncommitted or untracked changes, and commits that aren't on
# any remote. Otherwise asks once, y/n.
#
# Talks on stdin/stdout: branch_app.sh runs it through fzf's execute,
# which hands it the popup's terminal.

source "$(dirname "$0")/project_lib.sh"

dir=$1 session=${2//[.:]/_} kind=$4
[ -n "$3" ] && export TMUX_CLIENT="$3"
scripts="$(cd "$(dirname "$0")" && pwd)"

# Prints the reason and waits for a key, so it's read before the popup
# list comes back.
refuse() {
  printf '\n  \e[31m✗\e[0m %s\n\n  nothing was changed - press any key\n' "$1"
  read -rsn1 _
  exit 1
}

[ "$kind" = header ] && exit 0
[ -n "$session" ] || [ -n "$dir" ] || refuse "nothing selected"
[ "$kind" = remote ] && refuse "remote only: there's nothing local to close, and remote branches are never deleted"
is_main_session "$session" && refuse "$session is a main session"

# What's there to work with
pin=$(awk -F'\t' -v s="$session" '$1 == s { print $2 "\x1f" $3; exit }' "$PIN_FILE" 2>/dev/null)
[ -n "$dir" ] || dir=${pin%%$'\x1f'*}
project=${pin#*$'\x1f'}
[ "$pin" = "$project" ] && project=""
running=""
tmux has-session -t "=$session" 2>/dev/null && running=1
[ -n "$project" ] || { [ -n "$running" ] && project=$(tmux show-option -qv -t "$session" @display_name); }
[ -n "$project" ] || { [ -n "$dir" ] && project=$(project_display_name "$dir"); }

branch="" main_dir="" local_branch="" merged=""
if [ -n "$dir" ] && [ -d "$dir" ]; then
  [ -d "$dir/.git" ] && refuse "$dir is the main checkout (it holds the real .git) - never closed"
  common=$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  top=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)
  if [ -z "$common" ] || [ "$top" != "$(cd "$dir" && pwd -P)" ]; then
    refuse "$dir isn't a git worktree - ctrl-x unpins it, prefix+X kills its session"
  fi
  main_dir=$(dirname "$common")
  branch=$(branch_of "$dir")
  is_base_branch "$branch" && refuse "$branch is a base branch - never closed"

  status=$(git -C "$dir" status --porcelain 2>/dev/null) \
    || refuse "could not inspect changes in $dir"
  [ -n "$status" ] && refuse "$branch has uncommitted changes (git status in $dir)"
  if git -C "$dir" rev-parse --verify --quiet '@{u}' >/dev/null; then
    ahead=$(git -C "$dir" rev-list --count '@{u}..HEAD') \
      || refuse "could not inspect unpushed commits in $dir"
    where=$(git -C "$dir" rev-parse --abbrev-ref '@{u}')
  else
    ahead=$(git -C "$dir" rev-list --count HEAD --not --remotes) \
      || refuse "could not inspect unpushed commits in $dir"
    where="any remote"
  fi
  [ "$ahead" -gt 0 ] && refuse "$branch has $ahead commit(s) not on $where - push them first"

  # merged = in the main checkout's branch, or in that branch's upstream
  if git -C "$main_dir" show-ref --verify --quiet "refs/heads/$branch"; then
    local_branch=1
    base=$(branch_of "$main_dir")
    if git -C "$main_dir" merge-base --is-ancestor "refs/heads/$branch" HEAD 2>/dev/null \
      || { up=$(git -C "$main_dir" rev-parse --verify --quiet "$base@{u}") \
        && git -C "$main_dir" merge-base --is-ancestor "refs/heads/$branch" "$up" 2>/dev/null; }; then
      merged=1
    fi
  fi
elif [ -n "$dir" ]; then
  # an old pin whose folder is gone: judge it by the folder's name
  case "$(basename "$dir")" in
  master|develop|production|release-*|release_*) refuse "$(basename "$dir") is a base branch - never closed" ;;
  esac
fi

claude_dir="$HOME/.claude/projects/$(printf '%s' "$dir" | sed 's/[^A-Za-z0-9]/-/g')"

# One confirmation, listing exactly what happens
printf '\n  Close \e[1m%s\e[0m%s?\n\n' "${branch:-$(session_label "$session")}" "${project:+ ($project)}"
[ -n "$running" ] && printf '    kill session %s\n' "$session"
[ -n "$main_dir" ] && printf '    git worktree remove %s\n' "$dir"
[ -n "$pin" ] && printf '    unpin it\n'
printf '    drop its bios row and ~/.cache/tmux-* entries\n'
if [ -n "$merged" ]; then
  printf '    git branch -d %s (merged)\n' "$branch"
  [ -d "$claude_dir" ] && printf '    remove its claude history (%s)\n' "${claude_dir/#$HOME/\~}"
elif [ -n "$local_branch" ]; then
  printf '    branch %s kept: not merged into %s\n' "$branch" "$base"
fi
printf '\n  nothing is pushed or deleted on the remote.  y/n '
read -rsn1 answer
printf '\n'
[ "$answer" = y ] || [ "$answer" = Y ] || exit 0

# 1. session: nobody stays on it while it goes away
if [ -n "$running" ]; then
  if [ -n "$(tmux list-clients -t "=$session" 2>/dev/null)" ]; then
    tmux has-session -t =Sys 2>/dev/null || "$HOME/.config/tmux/bootstrap_sys.sh" --force
    tmux list-clients -t "=$session" -F '#{client_name}' | while IFS= read -r c; do
      tmux switch-client -c "$c" -t =Sys
    done
  fi
  tmux kill-session -t "=$session"
fi

# 2. worktree
if [ -n "$main_dir" ]; then
  if ! err=$(git -C "$main_dir" worktree remove "$dir" 2>&1); then
    printf '\n  \e[31m✗\e[0m git worktree remove refused:\n  %s\n\n  the pin is kept - press any key\n' "$err"
    read -rsn1 _
    exit 1
  fi
fi

# 3. pin, bios
"$scripts/pins.sh" unpin "$session"
"$scripts/session_bios.sh" remove "$session"

# 4. merged only: local branch, claude history
if [ -n "$merged" ]; then
  if git -C "$main_dir" branch -d "$branch" >/dev/null 2>&1; then
    [ -d "$claude_dir" ] && rm -rf "$claude_dir"
  else
    printf '  git branch -d %s refused - kept it and its claude history\n' "$branch"
  fi
fi

# 5. caches: any ~/.cache/tmux-* file holding exactly this session or
# folder (last session / last branch / drop-down), and the claude
# "project:branch" marker ai_launch.sh leaves
for f in "$HOME"/.cache/tmux-* "$HOME"/.cache/tmux-*/*; do
  [ -f "$f" ] || continue
  case "$f" in *.pid) continue ;; esac
  c=$(head -c 4096 "$f")
  { [ "$c" = "$session" ] || { [ -n "$dir" ] && [ "$c" = "$dir" ]; }; } && rm -f "$f"
done
if [ -n "$project" ] && [ -n "$branch" ]; then
  name="${project}:${branch}"
  rm -f "$HOME/.cache/tmux-ai-sessions/${name//\//_}"
fi

client_msg "Closed ${branch:-$session}"
printf '  \e[32m✓\e[0m closed\n'
