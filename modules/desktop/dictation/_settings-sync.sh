#!/usr/bin/env bash
# Pin Handy settings in settings_store.json (exits 0 in every handled case).
#
# Usage: handy-settings-sync <pinned.json>
# Env:   HANDY_SETTINGS_JQ  path to _settings.jq (required; the Nix package
#                           sets it to the jq program in the store)
#        XDG_DATA_HOME      defaults to $HOME/.local/share
#
# A missing file is created; an unreadable/non-object file is moved to
# settings_store.json.bak and replaced. The write is atomic (temp file + mv).
set -euo pipefail

pinned=${1:?usage: handy-settings-sync <pinned.json>}
program=${HANDY_SETTINGS_JQ:?HANDY_SETTINGS_JQ must point to _settings.jq}

dir=${XDG_DATA_HOME:-$HOME/.local/share}/com.pais.handy
file=$dir/settings_store.json

mkdir -p "$dir"
tmp=$(mktemp "$dir/.settings_store.XXXXXX")
trap 'rm -f "$tmp"' EXIT

merge() { jq --slurpfile pinned "$pinned" -f "$program" "$@"; }

if [ ! -e "$file" ]; then
  merge <<<'{}' >"$tmp"
elif ! merge "$file" >"$tmp" 2>/dev/null; then
  mv -f "$file" "$file.bak"
  merge <<<'{}' >"$tmp"
fi

mv -f "$tmp" "$file"
