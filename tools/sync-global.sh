#!/usr/bin/env bash
set -euo pipefail

printf 'Refresh the global toolkit from the latest release with an explicit tool list:\n'
printf "  curl -fsSL --proto '=https' --proto-redir '=https' https://github.com/bendfeldt/Project-Mindflayer/releases/latest/download/bootstrap.sh | bash -s -- --global --tools <tools>\n"
printf 'Files you edited are kept; add --force to back them up and replace them.\n'
