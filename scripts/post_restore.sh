#!/usr/bin/env bash
# tmux-resurrect post-restore hook. Create Sys if missing and return its
# `main` window to $HOME.
"$HOME/.config/tmux/bootstrap_sys.sh" --force
tmux has-session -t =Sys 2>/dev/null && tmux send-keys -t =Sys:main "cd $HOME" Enter
