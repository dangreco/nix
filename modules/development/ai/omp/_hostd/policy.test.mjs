import { afterAll, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { matchRequest } from "./policy.mjs";

// Same shape and templates as the policy sandbox.nix generates.
const policy = {
  templates: [
    {
      name: "nixos-rebuild-root",
      root: true,
      exe: "/sys/bin/nixos-rebuild",
      argv: [{ lit: "nixos-rebuild" }, { oneOf: ["switch", "boot", "test"] }, { lit: "--flake" }, { flakeRef: true }],
      rest: false,
    },
    {
      name: "nixos-rebuild-build",
      root: false,
      exe: "/sys/bin/nixos-rebuild",
      argv: [{ lit: "nixos-rebuild" }, { lit: "build" }, { lit: "--flake" }, { flakeRef: true }],
      rest: false,
    },
    {
      name: "flatpak-run",
      root: false,
      exe: "/sys/bin/flatpak",
      argv: [{ lit: "flatpak" }, { lit: "run" }, { oneOf: ["com.orcaslicer.OrcaSlicer", "org.freecad.FreeCAD"] }],
      rest: true,
    },
  ],
};

const ws = realpathSync(mkdtempSync(join(tmpdir(), "hostd-ws-")));
const outside = realpathSync(mkdtempSync(join(tmpdir(), "hostd-out-")));
writeFileSync(join(ws, "flake.nix"), "{}");
mkdirSync(join(ws, "sub"));
writeFileSync(join(ws, "sub", "flake.nix"), "{}");
symlinkSync(outside, join(ws, "out"));
afterAll(() => {
  rmSync(ws, { recursive: true, force: true });
  rmSync(outside, { recursive: true, force: true });
});

describe("matchRequest", () => {
  test("root rebuild of a workspace flake", () => {
    const m = matchRequest(["nixos-rebuild", "switch", "--flake", ".#mezcal"], policy, ws);
    expect(m.ok).toBe(true);
    expect(m.name).toBe("nixos-rebuild-root");
    expect(m.root).toBe(true);
    expect(m.argv).toEqual(["nixos-rebuild", "switch", "--flake", `${ws}#mezcal`]);
    expect(m.exe).toBe("/sys/bin/nixos-rebuild");
  });

  test("build of a flake in a workspace subdirectory is not root", () => {
    const m = matchRequest(["nixos-rebuild", "build", "--flake", "./sub#sake"], policy, ws);
    expect(m.ok).toBe(true);
    expect(m.root).toBe(false);
    expect(m.argv.at(-1)).toBe(`${ws}/sub#sake`);
  });

  test("workspace given through a symlink still matches", () => {
    const link = join(outside, "ws-link");
    symlinkSync(ws, link);
    const m = matchRequest(["nixos-rebuild", "build", "--flake", ".#sake"], policy, link);
    expect(m.ok).toBe(true);
    expect(m.argv.at(-1)).toBe(`${ws}#sake`);
  });

  for (const [label, argv] of [
    ["parent directory flake", ["nixos-rebuild", "switch", "--flake", "../x#mezcal"]],
    ["symlink out of the workspace", ["nixos-rebuild", "switch", "--flake", "out#mezcal"]],
    ["absolute path outside", ["nixos-rebuild", "switch", "--flake", `${outside}#mezcal`]],
    ["shell metacharacters in the host", ["nixos-rebuild", "switch", "--flake", ".#mezcal;rm"]],
    ["extra trailing args", ["nixos-rebuild", "switch", "--flake", ".#mezcal", "--option", "x", "y"]],
    ["no flake", ["nixos-rebuild", "switch"]],
    ["unknown action", ["nixos-rebuild", "dry-activate", "--flake", ".#mezcal"]],
    ["arbitrary command", ["bash", "-c", "id"]],
    ["unlisted flatpak app", ["flatpak", "run", "org.evil.App"]],
    ["empty request", []],
  ]) {
    test(`refuses ${label}`, () => {
      const m = matchRequest(argv, policy, ws);
      expect(m.ok).toBe(false);
      expect(typeof m.reason).toBe("string");
    });
  }

  test("listed flatpak app with trailing args", () => {
    const m = matchRequest(["flatpak", "run", "org.freecad.FreeCAD", "--console", "x.py"], policy, ws);
    expect(m.ok).toBe(true);
    expect(m.root).toBe(false);
    expect(m.argv).toEqual(["flatpak", "run", "org.freecad.FreeCAD", "--console", "x.py"]);
  });

  test("non-string arguments are refused", () => {
    const m = matchRequest(["nixos-rebuild", "switch", "--flake", { x: 1 }], policy, ws);
    expect(m.ok).toBe(false);
  });
});
