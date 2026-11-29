#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 5 ]; then
  printf 'Uso: %s <worktree> <issue> <rol> <run_id> <lease_id>\n' "$0" >&2
  exit 64
fi

worktree=$1
issue=$2
role=$3
run_id=$4
lease_id=$5

cd -- "$worktree"
exec bk run "$issue" --role "$role" --orchestrated --supervised "$run_id" "$lease_id"
