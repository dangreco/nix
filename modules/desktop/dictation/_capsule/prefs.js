import Adw from "gi://Adw";
import Gio from "gi://Gio";
import Gtk from "gi://Gtk";

import { ExtensionPreferences } from "resource:///org/gnome/Shell/Extensions/js/extensions/prefs.js";

export default class DictationCapsulePreferences extends ExtensionPreferences {
  fillPreferencesWindow(window) {
    const settings = this.getSettings();
    // Keep the settings object alive as long as the window.
    window._settings = settings;

    const page = new Adw.PreferencesPage();
    const group = new Adw.PreferencesGroup({ title: "Panel position" });
    page.add(group);

    const follow = new Adw.SwitchRow({ title: "Next to the system menu" });
    group.add(follow);

    const position = new Adw.SpinRow({
      title: "Position",
      subtitle: "Index in the right side of the top bar, counted from the left",
      adjustment: new Gtk.Adjustment({ lower: 0, upper: 20, step_increment: 1, page_increment: 5 }),
    });
    group.add(position);

    settings.bind("follow-system-menu", follow, "active", Gio.SettingsBindFlags.DEFAULT);
    settings.bind("position", position, "value", Gio.SettingsBindFlags.DEFAULT);
    settings.bind(
      "follow-system-menu",
      position,
      "sensitive",
      Gio.SettingsBindFlags.GET | Gio.SettingsBindFlags.INVERT_BOOLEAN,
    );

    window.add(page);
  }
}
