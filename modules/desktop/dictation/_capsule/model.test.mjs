import { describe, expect, test } from "bun:test";
import { CapsuleModel, Phase, formatElapsed } from "./model.js";

describe("capsule model", () => {
  test("formats", () => {
    expect(formatElapsed(0)).toBe("0:00");
    expect(formatElapsed(7_400)).toBe("0:07");
    expect(formatElapsed(725_000)).toBe("12:05");
    expect(formatElapsed(3_660_000)).toBe("61:00");
  });

  test("flow", () => {
    const m = new CapsuleModel();
    m.onBusState("recording", 0);
    expect(m.visible).toBe(true);
    expect(m.phase).toBe(Phase.RECORDING);
    m.onBusState("transcribing", 3000);
    expect(m.phase).toBe(Phase.TRANSCRIBING);
    expect(m.elapsedText(9000)).toBe("0:03");
    m.onBusState("done", 4000);
    expect(m.phase).toBe(Phase.DONE);
    m.onBusState("idle", 4010);
    expect(m.phase).toBe(Phase.DONE);
    m.tick(4899);
    expect(m.visible).toBe(true);
    m.tick(4901);
    expect(m.visible).toBe(false);
    expect(m.phase).toBe(Phase.HIDDEN);
    expect(m.elapsedText(5000)).toBe("0:00");
  });

  test("error_and_cancel", () => {
    for (const s of ["error", "cancelled"]) {
      const m = new CapsuleModel();
      m.onBusState("recording", 0);
      m.onBusState(s, 0);
      expect(m.phase).toBe(Phase.ERROR);
      m.tick(1199);
      expect(m.visible).toBe(true);
      m.tick(1201);
      expect(m.visible).toBe(false);
    }
  });

  test("repress_during_done", () => {
    const m = new CapsuleModel();
    m.onBusState("recording", 0);
    m.onBusState("transcribing", 100);
    m.onBusState("done", 200);
    m.onBusState("recording", 500);
    expect(m.phase).toBe(Phase.RECORDING);
    expect(m.elapsedText(500)).toBe("0:00");
    m.tick(2000);
    expect(m.visible).toBe(true);
  });

  test("locked_update_keeps_timer", () => {
    const m = new CapsuleModel();
    m.onBusState("recording", 0);
    m.onBusState("recording", 2000);
    expect(m.elapsedText(5000)).toBe("0:05");
  });

  test("name_vanished", () => {
    const m = new CapsuleModel();
    m.onBusState("recording", 0);
    m.onNameVanished(10);
    expect(m.visible).toBe(false);
  });

  test("initial_states", () => {
    for (const s of ["done", "error", "cancelled", "idle"]) {
      const m = new CapsuleModel();
      m.onBusState(s, 0, { initial: true });
      expect(m.visible).toBe(false);
    }
    const m = new CapsuleModel();
    m.onBusState("recording", 0, { initial: true });
    expect(m.visible).toBe(true);
    const t = new CapsuleModel();
    t.onBusState("transcribing", 0, { initial: true });
    expect(t.phase).toBe(Phase.TRANSCRIBING);
  });

  test("late_outcome_while_hidden_ignored", () => {
    const m = new CapsuleModel();
    m.onBusState("done", 0);
    expect(m.visible).toBe(false);
    m.onBusState("cancelled", 0);
    expect(m.visible).toBe(false);
  });

  test("idle_hides_active_take", () => {
    const m = new CapsuleModel();
    m.onBusState("recording", 0);
    m.onBusState("idle", 10);
    expect(m.visible).toBe(false);
  });

  test("watchdog", () => {
    const m = new CapsuleModel();
    m.onBusState("transcribing", 0);
    m.tick(119_999);
    expect(m.visible).toBe(true);
    m.tick(120_001);
    expect(m.visible).toBe(false);
  });

  test("bars", () => {
    const m = new CapsuleModel();
    m.onBusState("recording", 0);
    m.onLevels(Array(10).fill(1), 0);
    m.tick(100);
    expect(m.bars.length).toBe(5);
    expect(m.bars.every((b) => b > 0.9 && b <= 1)).toBe(true);
    m.onLevels(Array(10).fill(0), 100);
    m.tick(210);
    expect(m.bars.length).toBe(5);
    expect(m.bars.every((b) => b < 0.45)).toBe(true);
  });

  test("bars_fold_groups_and_small_n", () => {
    const m = new CapsuleModel();
    m.onBusState("recording", 0);
    m.onLevels([1, 1, 0, 0, 0, 0, 0, 0, 0, 0], 0);
    m.tick(1000);
    expect(m.bars[0]).toBeGreaterThan(0.99);
    expect(m.bars[1]).toBeLessThan(0.01);
    const s = new CapsuleModel();
    s.onBusState("recording", 0);
    s.onLevels([1], 0);
    s.tick(1000);
    expect(s.bars.length).toBe(5);
    expect(s.bars.every((b) => b > 0.99)).toBe(true);
  });

  test("bars_rise_gradually_after_idle_gap", () => {
    // Hidden ticking, then a take: the gap must not count as smoothing time.
    const m = new CapsuleModel();
    m.tick(0);
    m.tick(16);
    m.onBusState("recording", 10_000);
    m.onLevels(Array(5).fill(1), 10_005);
    m.tick(10_016);
    expect(m.bars.every((b) => b > 0 && b < 0.5)).toBe(true);

    // Same after a completed take that hid.
    const n = new CapsuleModel();
    n.onBusState("recording", 0);
    n.onLevels(Array(5).fill(1), 0);
    n.tick(16);
    n.onBusState("done", 20);
    n.tick(1000);
    n.onBusState("recording", 50_000);
    n.onLevels(Array(5).fill(1), 50_005);
    n.tick(50_016);
    expect(n.bars.every((b) => b > 0 && b < 0.5)).toBe(true);
  });

  test("bars_rise_gradually_without_hidden_ticks", () => {
    // B: initial idle, no ticks, long gap, then a take.
    const b = new CapsuleModel();
    b.onBusState("idle", 0, { initial: true });
    b.onBusState("recording", 300_000);
    b.onLevels(Array(5).fill(1), 300_005);
    b.tick(300_016);
    expect(b.bars.every((v) => v > 0 && v < 0.5)).toBe(true);

    // C: take hides on tick, idle arrives, nothing ticks, next take much later.
    const c = new CapsuleModel();
    c.onBusState("recording", 0);
    c.onBusState("done", 10);
    c.tick(1000);
    c.onBusState("idle", 1010);
    c.onBusState("recording", 60_000);
    c.onLevels(Array(5).fill(1), 60_005);
    c.tick(60_016);
    expect(c.bars.every((v) => v > 0 && v < 0.5)).toBe(true);
  });

  test("non_finite_levels_count_as_zero", () => {
    const m = new CapsuleModel();
    m.onBusState("recording", 0);
    m.onLevels([NaN, NaN, Infinity, 1, 1], 0);
    m.tick(1000);
    expect(m.bars.every(Number.isFinite)).toBe(true);
    m.onLevels(Array(5).fill(1), 1000);
    m.tick(2000);
    expect(m.bars.every((b) => b > 0.99)).toBe(true);
  });

  test("levels_ignored_outside_recording", () => {
    const m = new CapsuleModel();
    m.onBusState("recording", 0);
    m.onBusState("transcribing", 10);
    m.onLevels(Array(5).fill(1), 20);
    m.tick(500);
    expect(m.bars.length).toBe(5);
    expect(m.bars.every((b) => b < 0.01)).toBe(true);
  });
});
