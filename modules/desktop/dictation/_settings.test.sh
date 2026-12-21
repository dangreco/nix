#!/usr/bin/env bash
# Tests for _settings-sync.sh / _settings.jq. Run from anywhere.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
model='handy-computer/parakeet-unified-en-0.6b-gguf/parakeet-unified-en-0.6b-Q8_0.gguf'

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

pinned=$work/pinned.json
cat >"$pinned" <<JSON
{
  "keyboard_implementation": "handy_keys",
  "shortcut_activation": "hold_or_toggle",
  "typing_tool": "ydotool",
  "overlay_style": "none",
  "selected_model": "$model",
  "auto_submit": false,
  "autostart_enabled": false,
  "start_hidden": true,
  "show_tray_icon": false,
  "update_checks_enabled": false,
  "always_on_microphone": false,
  "onboarding_completed": true
}
JSON

export HANDY_SETTINGS_JQ=$here/_settings.jq

# new_case <name>: fresh XDG_DATA_HOME, prints the settings file path
new_case() {
  export XDG_DATA_HOME=$work/$1
  mkdir -p "$XDG_DATA_HOME/com.pais.handy"
  file=$XDG_DATA_HOME/com.pais.handy/settings_store.json
}
sync() { bash "$here/_settings-sync.sh" "$pinned"; }
check() { # check <jq filter> <expected raw output>
  local got
  got=$(jq -r "$1" "$file")
  if [ "$got" != "$2" ]; then
    echo "FAIL $case_name: $1 => '$got', want '$2'" >&2
    exit 1
  fi
}

case_name=missing_file_created
new_case $case_name
rm -rf "$XDG_DATA_HOME/com.pais.handy"
sync
check '.settings.typing_tool' ydotool
check '.settings.bindings.transcribe.current_binding' ctrl_right
check '.settings.bindings.transcribe.default_binding' ctrl+space
check '.settings.selected_model' "$model"

case_name=keeps_unpinned
new_case $case_name
echo '{"settings":{"audio_feedback":true,"custom_words":["Nix"],"typing_tool":"auto"}}' >"$file"
sync
check '.settings.audio_feedback' true
check '.settings.custom_words | tostring' '["Nix"]'
check '.settings.typing_tool' ydotool

case_name=keeps_binding_fields
new_case $case_name
echo '{"settings":{"bindings":{"transcribe":{"id":"transcribe","name":"X","current_binding":"alt+a"},"cancel":{"id":"cancel","current_binding":"escape"}}}}' >"$file"
sync
check '.settings.bindings.transcribe.name' X
check '.settings.bindings.transcribe.current_binding' ctrl_right
check '.settings.bindings.cancel | tostring' '{"id":"cancel","current_binding":"escape"}'

case_name=corrupt_file_backed_up
new_case $case_name
printf '{not json' >"$file"
sync
if [ "$(cat "$file.bak")" != '{not json' ]; then
  echo "FAIL $case_name: backup differs" >&2
  exit 1
fi
check '.settings.typing_tool' ydotool
check '.settings.bindings.transcribe.current_binding' ctrl_right

case_name=idempotent
new_case $case_name
echo '{"settings":{"audio_feedback":true}}' >"$file"
sync
first=$(cat "$file")
sync
if [ "$first" != "$(cat "$file")" ]; then
  echo "FAIL $case_name: second sync changed the file" >&2
  exit 1
fi

echo "all settings tests passed"
