# Merge pinned Handy settings into settings_store.json.
# Usage: jq --slurpfile pinned <pinned.json> -f _settings.jq <settings_store.json>
# Unpinned settings are kept. bindings.transcribe keeps its existing fields;
# only current_binding is forced.
.settings = (
  (.settings // {})
  | .bindings = ((.bindings | objects) // {})
  | .bindings.transcribe = (
      ((.bindings.transcribe | objects) // {
        id: "transcribe",
        name: "Transcribe",
        description: "Converts your speech into text.",
        default_binding: "ctrl+space"
      }) + {current_binding: "ctrl_right"}
    )
  | . * $pinned[0]
)
