// Dictation capsule: top bar pill driven by Handy's session-bus status service.
// State logic lives in model.js; this file is the GNOME Shell view only.

import Clutter from "gi://Clutter";
import Gio from "gi://Gio";
import GLib from "gi://GLib";
import St from "gi://St";

import { Extension } from "resource:///org/gnome/shell/extensions/extension.js";
import * as Main from "resource:///org/gnome/shell/ui/main.js";
import * as PanelMenu from "resource:///org/gnome/shell/ui/panelMenu.js";

import { CapsuleModel, Phase } from "./model.js";

const BUS_NAME = "com.pais.Handy.Status";
const OBJECT_PATH = "/com/pais/Handy/Status";
const INTERFACE = "com.pais.Handy.Status1";

const BAR_COUNT = 5;
const BAR_MIN = 3;
const BAR_RANGE = 12; // 3 + 12 * level => 3..15 px
// St rounds box spacing to whole pixels, so the bars are placed by hand:
// 3 px bars on a 5.5 px pitch (2.5 px gap), centred in a 26 x 18 px cell.
const BAR_W = 3;
const BAR_PITCH = 5.5;
const BARS_W = 26;
const BARS_H = 18;
const BARS_X0 = (BARS_W - ((BAR_COUNT - 1) * BAR_PITCH + BAR_W)) / 2;

// Show/hide (Global Constraints).
const WIDTH_MS = 320;
const FADE_MS = 180;
const FADE_DELAY_MS = 60;
const SCALE_MS = 360;
const SCALE_FROM = 0.7;
// Bars <-> check / muted mic swap.
const SWAP_FADE_MS = 200;
const SWAP_SCALE_MS = 260;
const SWAP_SCALE_FROM = 0.6;
// Error shake: translation_x keyframes over ~380 ms.
const SHAKE_X = [-4, 4, -3, 2, 0];
const SHAKE_STEP_MS = 76;

const PILL_X = 2; // mockup's 2px left padding; the 3px right one is CSS
const DIM_OPACITY = Math.round(0.55 * 255);

const PHASE_CLASSES = ["recording", "transcribing", "done", "error"];

const nowMs = () => GLib.get_monotonic_time() / 1000;

// Cross-fade + scale a widget in or out (mockup `.gone`).
function swapTo(actor, shown) {
  actor.ease({
    opacity: shown ? 255 : 0,
    duration: SWAP_FADE_MS,
    mode: Clutter.AnimationMode.EASE_OUT_QUAD,
  });
  actor.ease({
    scale_x: shown ? 1 : SWAP_SCALE_FROM,
    scale_y: shown ? 1 : SWAP_SCALE_FROM,
    duration: SWAP_SCALE_MS,
    mode: Clutter.AnimationMode.EASE_OUT_QUINT,
  });
}

function swapInit(actor, shown) {
  actor.set_pivot_point(0.5, 0.5);
  actor.opacity = shown ? 255 : 0;
  actor.set_scale(shown ? 1 : SWAP_SCALE_FROM, shown ? 1 : SWAP_SCALE_FROM);
}

export default class DictationCapsule extends Extension {
  enable() {
    this._model = new CapsuleModel();
    this._open = false;
    this._phase = Phase.RECORDING; // what the view is built to show
    this._shakeToken = 0;
    this._proxy = null;
    this._proxyCancellable = null;
    this._proxySignals = [];

    this._settings = this.getSettings();
    this._buildUi();
    Main.panel.addToStatusArea(this.uuid, this._button, this._panelIndex(), "right");
    this._settingsIds = ["follow-system-menu", "position"].map((key) =>
      this._settings.connect(`changed::${key}`, () => this._movePanelButton()),
    );
    // Extensions enable in load (directory) order, not the enabled-extensions
    // order, and later ones insert at fixed indices too (TopHat takes index 0),
    // shifting the capsule. Re-apply after any other item comes or goes;
    // set_child_at_index emits neither signal, so moves never retrigger this.
    this._moveIdleId = 0;
    this._boxIds = ["child-added", "child-removed"].map((signal) =>
      Main.panel._rightBox.connect(signal, (_box, child) => {
        if (child !== this._button.container) this._queueMovePanelButton();
      }),
    );

    // Drives the model and the bars; runs only while the capsule is showing.
    this._frame = new Clutter.Timeline({
      actor: this._button,
      duration: 1000,
      repeat_count: -1,
    });
    this._frameId = this._frame.connect("new-frame", () => this._onFrame());

    this._watchId = Gio.bus_watch_name(
      Gio.BusType.SESSION,
      BUS_NAME,
      Gio.BusNameWatcherFlags.NONE,
      () => this._connectProxy(),
      () => this._onNameVanished(),
    );
  }

  disable() {
    if (this._watchId) Gio.bus_unwatch_name(this._watchId);
    this._watchId = 0;
    this._dropProxy();

    for (const id of this._settingsIds ?? []) this._settings.disconnect(id);
    this._settingsIds = null;
    this._settings = null;
    for (const id of this._boxIds ?? []) Main.panel._rightBox.disconnect(id);
    this._boxIds = null;
    if (this._moveIdleId) GLib.Source.remove(this._moveIdleId);
    this._moveIdleId = 0;

    if (this._frame) {
      this._frame.stop();
      this._frame.disconnect(this._frameId);
      this._frame = null;
    }

    this._shakeToken++;
    this._button?.destroy();
    this._button = null;
    this._capsule = null;
    this._micOff = null;
    this._check = null;
    this._barsBox = null;
    this._bars = null;
    this._timer = null;
    this._model = null;
  }

  _buildUi() {
    this._button = new PanelMenu.Button(0.5, "Dictation", true);
    this._button.style_class = "dictation-button";
    this._button.reactive = false;
    this._button.can_focus = false;
    this._button.track_hover = false;
    this._button.visible = false;
    this._button.width = 0;

    this._capsule = new St.BoxLayout({
      style_class: "dictation-capsule recording",
      y_align: Clutter.ActorAlign.CENTER,
      opacity: 0,
      scale_x: SCALE_FROM,
      scale_y: SCALE_FROM,
    });
    this._capsule.set_pivot_point(0.5, 0.5);
    // FixedLayout keeps the pill at its natural size while the button's width
    // animates, so the pill is clipped rather than squeezed (label ellipsis).
    // The viewport carries the mockup's 0 3px 0 2px padding (ButtonBox ignores
    // CSS padding on the button itself). FixedLayout adds CSS padding to the
    // preferred size but does not offset children, so left is the pill's x and
    // right is CSS padding-right.
    const viewport = new St.Widget({
      style_class: "dictation-viewport",
      layout_manager: new Clutter.FixedLayout(),
      y_align: Clutter.ActorAlign.CENTER,
    });
    this._capsule.x = PILL_X;
    viewport.add_child(this._capsule);
    this._button.add_child(viewport);

    // Bars slot: bars (recording / transcribing) <-> check (done) <-> muted
    // mic (error). GNOME's own privacy indicator already shows the live mic.
    const mid = this._stack({ y_align: Clutter.ActorAlign.CENTER });
    this._barsBox = new St.Widget({
      layout_manager: new Clutter.FixedLayout(),
      width: BARS_W,
      height: BARS_H,
      x_align: Clutter.ActorAlign.CENTER,
      y_align: Clutter.ActorAlign.CENTER,
      x_expand: true,
    });
    this._bars = [];
    for (let i = 0; i < BAR_COUNT; i++) {
      const bar = new St.Widget({
        style_class: "dictation-bar",
        x: BARS_X0 + i * BAR_PITCH,
        width: BAR_W,
      });
      this._setBarHeight(bar, BAR_MIN);
      this._bars.push(bar);
      this._barsBox.add_child(bar);
    }
    this._check = new St.Icon({
      icon_name: "object-select-symbolic",
      style_class: "dictation-icon",
      x_align: Clutter.ActorAlign.CENTER,
      y_align: Clutter.ActorAlign.CENTER,
      x_expand: true,
    });
    this._micOff = new St.Icon({
      icon_name: "microphone-disabled-symbolic",
      style_class: "dictation-icon",
      x_align: Clutter.ActorAlign.CENTER,
      y_align: Clutter.ActorAlign.CENTER,
      x_expand: true,
    });
    this._barsBox.set_pivot_point(0.5, 0.5);
    swapInit(this._check, false);
    swapInit(this._micOff, false);
    mid.add_child(this._barsBox);
    mid.add_child(this._check);
    mid.add_child(this._micOff);

    this._timer = new St.Label({
      style_class: "dictation-timer",
      text: "0:00",
      x_align: Clutter.ActorAlign.END,
      y_align: Clutter.ActorAlign.CENTER,
    });

    this._capsule.add_child(mid);
    this._capsule.add_child(this._timer);
  }

  // Index in the panel's right box for the button, computed without the button
  // itself so it works both for the first insert and for a live move.
  _panelIndex() {
    const box = Main.panel._rightBox;
    const others = box.get_children().filter((c) => c !== this._button.container);
    if (this._settings.get_boolean("follow-system-menu")) {
      // Immediately left of the system menu, whatever other extensions add.
      const qs = Main.panel.statusArea.quickSettings?.container;
      return Math.max(0, others.indexOf(qs));
    }
    return Math.min(Math.max(0, this._settings.get_int("position")), others.length);
  }

  _movePanelButton() {
    const container = this._button.container;
    const box = Main.panel._rightBox;
    if (container.get_parent() !== box) return;
    // Reorder in place: remove_child would stop the open/close transitions
    // (and skip their onComplete), leaving the pill half open or closed.
    box.set_child_at_index(container, this._panelIndex());
  }

  // Batches a burst of panel changes (session startup) into one move.
  _queueMovePanelButton() {
    if (this._moveIdleId) return;
    this._moveIdleId = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
      this._moveIdleId = 0;
      this._movePanelButton();
      return GLib.SOURCE_REMOVE;
    });
  }

  _setBarHeight(bar, height) {
    bar.height = height;
    bar.y = (BARS_H - height) / 2;
  }

  // Overlapping children in one cell, sized to the largest.
  _stack(props) {
    return new St.Widget({ layout_manager: new Clutter.BinLayout(), ...props });
  }

  // --- D-Bus ---------------------------------------------------------

  _connectProxy() {
    this._dropProxy();
    const cancellable = new Gio.Cancellable();
    this._proxyCancellable = cancellable;
    Gio.DBusProxy.new_for_bus(
      Gio.BusType.SESSION,
      Gio.DBusProxyFlags.DO_NOT_AUTO_START,
      null,
      BUS_NAME,
      OBJECT_PATH,
      INTERFACE,
      cancellable,
      (_source, result) => {
        let proxy;
        try {
          proxy = Gio.DBusProxy.new_for_bus_finish(result);
        } catch (e) {
          if (!e.matches(Gio.IOErrorEnum, Gio.IOErrorEnum.CANCELLED)) logError(e, "dictation-capsule: proxy");
          return;
        }
        this._proxy = proxy;
        this._proxySignals = [
          proxy.connect("g-properties-changed", (_p, changed) => {
            const state = changed.lookup_value("State", null);
            if (state) this._onBusState(state.get_string()[0], false);
          }),
          proxy.connect("g-signal", (_p, _sender, name, params) => {
            if (name === "Levels") this._onLevels(params.deepUnpack()[0]);
          }),
        ];
        const state = proxy.get_cached_property("State");
        if (state) this._onBusState(state.get_string()[0], true);
      },
    );
  }

  _dropProxy() {
    this._proxyCancellable?.cancel();
    this._proxyCancellable = null;
    if (this._proxy) {
      for (const id of this._proxySignals) this._proxy.disconnect(id);
      this._proxy = null;
    }
    this._proxySignals = [];
  }

  _onNameVanished() {
    this._dropProxy();
    this._model.onNameVanished();
    this._sync(nowMs());
  }

  _onBusState(state, initial) {
    const now = nowMs();
    this._model.onBusState(state, now, { initial });
    this._sync(now);
  }

  _onLevels(levels) {
    this._model.onLevels(levels, nowMs());
  }

  // --- view ----------------------------------------------------------

  _onFrame() {
    const now = nowMs();
    this._model.tick(now);
    this._sync(now);
  }

  // Bring the actors in line with the model: open/close, phase, content.
  _sync(now) {
    const model = this._model;
    if (model.visible) {
      if (!this._open) this._show();
      this._render(now);
    } else if (this._open) {
      this._hide();
    }
  }

  _show() {
    this._open = true;
    this._button.visible = true;
    this._button.remove_transition("width");

    // Natural width with the pill fully laid out; resume from the current
    // width if a hide is still in flight.
    const from = this._button.width;
    this._button.width = -1;
    const [, natural] = this._button.get_preferred_width(-1);
    this._button.width = from;

    this._button.clip_to_allocation = true;
    this._button.ease({
      width: natural,
      duration: WIDTH_MS,
      mode: Clutter.AnimationMode.EASE_OUT_QUINT,
      onComplete: () => {
        if (!this._open) return;
        // Let later content (timer minutes) size the button again.
        this._button.width = -1;
        this._button.clip_to_allocation = false;
      },
    });
    this._capsule.ease({
      opacity: 255,
      delay: FADE_DELAY_MS,
      duration: FADE_MS,
      mode: Clutter.AnimationMode.EASE_OUT_QUAD,
    });
    this._capsule.ease({
      scale_x: 1,
      scale_y: 1,
      delay: FADE_DELAY_MS,
      duration: SCALE_MS,
      mode: Clutter.AnimationMode.EASE_OUT_QUINT,
    });
    this._frame.start();
  }

  _hide() {
    this._open = false;
    this._frame.stop();
    this._stopShake();
    this._button.clip_to_allocation = true;
    this._button.ease({
      width: 0,
      duration: WIDTH_MS,
      mode: Clutter.AnimationMode.EASE_OUT_QUINT,
      onComplete: () => {
        if (this._open) return;
        this._button.visible = false;
        this._resetView();
      },
    });
    this._capsule.ease({
      opacity: 0,
      duration: FADE_MS,
      mode: Clutter.AnimationMode.EASE_OUT_QUAD,
    });
    this._capsule.ease({
      scale_x: SCALE_FROM,
      scale_y: SCALE_FROM,
      duration: SCALE_MS,
      mode: Clutter.AnimationMode.EASE_OUT_QUINT,
    });
  }

  // Back to the fresh recording look while unmapped, so the next take does not
  // cross-fade from the previous outcome's colour.
  _resetView() {
    this._stopShake();
    this._phase = Phase.RECORDING;
    for (const cls of PHASE_CLASSES) {
      if (cls === Phase.RECORDING) this._capsule.add_style_class_name(cls);
      else this._capsule.remove_style_class_name(cls);
    }
    swapInit(this._micOff, false);
    swapInit(this._check, false);
    swapInit(this._barsBox, true);
    for (const bar of this._bars) {
      this._setBarHeight(bar, BAR_MIN);
      bar.translation_y = 0;
      bar.opacity = 255;
    }
    this._timer.remove_all_transitions();
    this._timer.opacity = 255;
    this._timer.text = "0:00";
  }

  _render(now) {
    const phase = this._model.phase;
    if (phase !== this._phase) {
      const prev = this._phase;
      this._phase = phase;
      this._onPhase(phase, prev);
    }

    const t = now / 1000;
    const levels = this._model.bars;
    const transcribing = phase === Phase.TRANSCRIBING;
    for (let i = 0; i < BAR_COUNT; i++) {
      const bar = this._bars[i];
      if (transcribing) {
        // Travelling dot wave (mockup driveBars "processing").
        const s = Math.sin(t * 7 - i * 0.9);
        this._setBarHeight(bar, BAR_MIN);
        bar.translation_y = s * 3.2;
        bar.opacity = Math.round((0.55 + 0.45 * (0.5 + 0.5 * s)) * 255);
      } else {
        this._setBarHeight(bar, BAR_MIN + BAR_RANGE * levels[i]);
        bar.translation_y = 0;
        bar.opacity = 255;
      }
    }

    const text = this._model.elapsedText(now);
    if (this._timer.text !== text) this._timer.text = text;
  }

  _onPhase(phase, prev) {
    for (const cls of PHASE_CLASSES) {
      if (cls === phase) this._capsule.add_style_class_name(cls);
      else this._capsule.remove_style_class_name(cls);
    }

    const error = phase === Phase.ERROR;
    const done = phase === Phase.DONE;
    swapTo(this._micOff, error);
    swapTo(this._check, done);
    swapTo(this._barsBox, !done && !error);
    // Mockup: the timer dims to 55% while transcribing.
    this._timer.ease({
      opacity: phase === Phase.TRANSCRIBING ? DIM_OPACITY : 255,
      duration: SWAP_FADE_MS,
      mode: Clutter.AnimationMode.EASE_OUT_QUAD,
    });

    if (error && prev !== Phase.ERROR) this._shake();
    else if (!error && prev === Phase.ERROR) this._stopShake();
  }

  // Cancel any shake in flight and put the pill back on centre. Clutter names
  // the implicit transition after the property: "translation-x".
  _stopShake() {
    this._shakeToken++;
    this._capsule.remove_transition("translation-x");
    this._capsule.translation_x = 0;
  }

  _shake() {
    this._stopShake();
    const token = this._shakeToken;
    const step = (i) => {
      if (token !== this._shakeToken || i >= SHAKE_X.length) return;
      this._capsule.ease({
        translation_x: SHAKE_X[i],
        duration: SHAKE_STEP_MS,
        mode: Clutter.AnimationMode.EASE_OUT_QUAD,
        onComplete: () => step(i + 1),
      });
    };
    step(0);
  }
}
