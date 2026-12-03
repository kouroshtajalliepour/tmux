#!/bin/bash
# Creates Sys and its standard windows if the session is missing.
#
# At config load (no args) it stays out of the way when there's a
# tmux-resurrect save to restore from - creating sessions before the
# restore would stop resurrect from restoring their saved panes. The
# post-restore hook and callers that need Sys immediately use --force
# to create it even when a save exists.

if [ "$1" != "--force" ] && [ -e "$HOME/.local/share/tmux/resurrect/last" ]; then
  exit 0
fi

tmux has-session -t =Sys 2>/dev/null && exit 0
tmux new-session -d -s Sys -n main -c "$HOME" || exit 1
tmux new-window -t =Sys: -n vpn
tmux new-window -t =Sys: -n networking
tmux new-window -t =Sys: -n ssh
tmux new-window -t =Sys: -n logs
