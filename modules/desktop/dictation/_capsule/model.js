// Capsule state model: pure logic, no imports, no platform APIs (GJS + Bun).

export const Phase = {
  HIDDEN: "hidden",
  RECORDING: "recording",
  TRANSCRIBING: "transcribing",
  DONE: "done",
  ERROR: "error",
};

export const Timing = {
  DONE_HIDE_MS: 900,
  ERROR_HIDE_MS: 1200,
  TRANSCRIBE_WATCHDOG_MS: 120000,
  RISE_MS: 25,
  FALL_MS: 110,
};

const BAR_COUNT = 5;

export function formatElapsed(ms) {
  const total = Math.floor(Math.max(0, ms) / 1000);
  const s = total % 60;
  return `${Math.floor(total / 60)}:${s < 10 ? "0" : ""}${s}`;
}

export class CapsuleModel {
  constructor() {
    this._phase = Phase.HIDDEN;
    this._recordStart = 0;
    this._frozenMs = 0; // elapsed recording time once recording ended
    this._hideAt = null;
    this._transcribeStart = 0;
    this._lastTick = null;
    this._bars = new Array(BAR_COUNT).fill(0);
    this._targets = new Array(BAR_COUNT).fill(0);
  }

  get phase() {
    return this._phase;
  }

  get visible() {
    return this._phase !== Phase.HIDDEN;
  }

  get bars() {
    return this._bars;
  }

  elapsedText(nowMs) {
    switch (this._phase) {
      case Phase.RECORDING:
        return formatElapsed(nowMs - this._recordStart);
      case Phase.HIDDEN:
        return "0:00";
      default:
        return formatElapsed(this._frozenMs);
    }
  }

  onBusState(state, nowMs, opts) {
    const initial = opts?.initial === true;
    switch (state) {
      case "recording":
        if (this._phase !== Phase.RECORDING) {
          this._recordStart = nowMs;
          this._frozenMs = 0;
          this._phase = Phase.RECORDING;
        }
        this._hideAt = null;
        break;
      case "transcribing":
        if (this._phase === Phase.TRANSCRIBING) break;
        this._freeze(nowMs);
        this._phase = Phase.TRANSCRIBING;
        this._transcribeStart = nowMs;
        this._hideAt = null;
        this._clearTargets();
        break;
      case "done":
      case "error":
      case "cancelled":
        // No take showing: nothing to conclude.
        if (initial || this._phase === Phase.HIDDEN) break;
        this._freeze(nowMs);
        if (state === "done") {
          this._phase = Phase.DONE;
          this._hideAt = nowMs + Timing.DONE_HIDE_MS;
        } else {
          this._phase = Phase.ERROR;
          this._hideAt = nowMs + Timing.ERROR_HIDE_MS;
        }
        this._clearTargets();
        break;
      case "idle":
        if (this._phase === Phase.RECORDING || this._phase === Phase.TRANSCRIBING) {
          this._hide();
        }
        break;
    }
    // Seed after the transition: a clock seeded while hidden would be stale.
    this._touch(nowMs);
  }

  onNameVanished() {
    this._hide();
  }

  onLevels(levels, nowMs) {
    this._touch(nowMs);
    const n = levels.length;
    if (this._phase !== Phase.RECORDING || n === 0) return;
    for (let i = 0; i < BAR_COUNT; i++) {
      const start = Math.floor((i * n) / BAR_COUNT);
      const end = Math.max(start + 1, Math.floor(((i + 1) * n) / BAR_COUNT));
      let sum = 0;
      for (let j = start; j < end; j++) {
        const x = levels[j];
        if (Number.isFinite(x)) sum += x;
      }
      const v = sum / (end - start);
      this._targets[i] = v < 0 ? 0 : v > 1 ? 1 : v;
    }
  }

  tick(nowMs) {
    if (this._hideAt !== null && nowMs >= this._hideAt) {
      this._hide();
    } else if (
      this._phase === Phase.TRANSCRIBING &&
      nowMs - this._transcribeStart > Timing.TRANSCRIBE_WATCHDOG_MS
    ) {
      this._hide();
    }

    // Not showing: drop the clock so the next take reseeds it instead of
    // smoothing over the whole idle gap.
    if (this._phase === Phase.HIDDEN) {
      this._lastTick = null;
      return;
    }

    const dt = this._lastTick === null ? 0 : Math.max(0, nowMs - this._lastTick);
    this._lastTick = nowMs;
    if (dt === 0) return;
    for (let i = 0; i < BAR_COUNT; i++) {
      const x = this._targets[i];
      const v = this._bars[i];
      const tau = x > v ? Timing.RISE_MS : Timing.FALL_MS;
      this._bars[i] = v + (x - v) * (1 - Math.exp(-dt / tau));
    }
  }

  _touch(nowMs) {
    if (this._lastTick === null && this._phase !== Phase.HIDDEN) this._lastTick = nowMs;
  }

  _freeze(nowMs) {
    if (this._phase === Phase.RECORDING) this._frozenMs = nowMs - this._recordStart;
    else if (this._phase === Phase.HIDDEN) this._frozenMs = 0;
  }

  _clearTargets() {
    this._targets.fill(0);
  }

  _hide() {
    this._phase = Phase.HIDDEN;
    this._hideAt = null;
    this._lastTick = null;
    this._clearTargets();
    this._bars.fill(0);
  }
}
