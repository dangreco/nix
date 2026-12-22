#!/usr/bin/env bash
# Pin Handy settings in settings_store.json (exits 0 in every handled case).
#
# Usage: handy-settings-sync <pinned.json>
# Env:   HANDY_SETTINGS_JQ  path to _settings.jq (required; the Nix package
#                           sets it to the jq program in the store)
#        XDG_DATA_HOME      defaults to $HOME/.local/share
#
# A missing file is created; a file that is not a JSON object (or whose
# "settings" is not an object) is moved to settings_store.json.bak and
# replaced. Any other failure (bad pinned file or program, unreadable store,
# write error) exits non-zero and leaves the store untouched.
# The write is atomic (temp file + mv).
set -euo pipefail

pinned=${1:?usage: handy-settings-sync <pinned.json>}
program=${HANDY_SETTINGS_JQ:?HANDY_SETTINGS_JQ must point to _settings.jq}

dir=${XDG_DATA_HOME:-$HOME/.local/share}/com.pais.handy
file=$dir/settings_store.json

mkdir -p "$dir"
tmp=$(mktemp "$dir/.settings_store.XXXXXX")
trap 'rm -f "$tmp"' EXIT

merge() { jq --slurpfile pinned "$pinned" -f "$program" "$@"; }

# Validate pinned file, program and temp-file writability before touching the store.
merge <<<'{}' >"$tmp"

if [ ! -e "$file" ]; then
  : # $tmp already holds the pinned-only store
elif [ ! -r "$file" ]; then
  echo "handy-settings-sync: $file is not readable" >&2
  exit 1
elif jq -e 'type == "object" and ((.settings // {}) | type == "object")' "$file" >/dev/null 2>&1; then
  merge "$file" >"$tmp"
else
  echo "handy-settings-sync: $file unusable, moved to $file.bak" >&2
  mv -f "$file" "$file.bak"
fi

mv -f "$tmp" "$file"
