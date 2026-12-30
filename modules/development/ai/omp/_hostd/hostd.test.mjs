import { afterEach, describe, expect, test } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { commandArgv, dialogArgs, startHostd } from "./hostd.mjs";

const policy = {
  templates: [
    { name: "echo", root: false, argv: [{ lit: "say" }, { oneOf: ["hi", "slow"] }], rest: false },
  ],
};

const hostRun = join(import.meta.dir, "host-run.mjs");
const cleanups = [];
afterEach(async () => {
  while (cleanups.length) await cleanups.pop()();
});

async function setup({ confirm, run }) {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), "hostd-")));
  const socketPath = join(dir, "hostd.sock");
  const daemon = await startHostd({ socketPath, workspace: dir, policy, confirm, run });
  cleanups.push(async () => {
    await daemon.close();
    rmSync(dir, { recursive: true, force: true });
  });
  return { dir, socketPath };
}

async function client(socketPath, args) {
  const proc = Bun.spawn([process.execPath, hostRun, ...args], {
    env: { ...process.env, OMP_HOSTD_SOCKET: socketPath },
    stdout: "pipe",
    stderr: "pipe",
  });
  const [stdout, stderr, code] = await Promise.all([
    new Response(proc.stdout).text(),
    new Response(proc.stderr).text(),
    proc.exited,
  ]);
  return { stdout, stderr, code };
}

const approve = async () => true;
const fakeRun = async (match, emit) => {
  emit("stdout", Buffer.from(`${match.argv[1]}\n`));
  emit("stderr", Buffer.from("note\n"));
  return 0;
};

// The executable comes from the policy, never from a PATH lookup: the user's PATH
// may hold workspace directories (.venv/bin, node_modules/.bin) the jail writes.
describe("commandArgv", () => {
  test("root commands run the policy's executable through the policy's run0", () => {
    const argv = commandArgv(
      { root: true, exe: "/sys/bin/nixos-rebuild", argv: ["nixos-rebuild", "switch"] },
      "/sys/bin/run0",
    );
    expect(argv).toEqual(["/sys/bin/run0", "--", "/sys/bin/nixos-rebuild", "switch"]);
  });

  test("non-root commands run the policy's executable", () => {
    expect(commandArgv({ root: false, exe: "/sys/bin/flatpak", argv: ["flatpak", "run", "x"] }, "/r")).toEqual([
      "/sys/bin/flatpak",
      "run",
      "x",
    ]);
  });
});

describe("dialogArgs", () => {
  const text = (args) => args[args.indexOf("--text") + 1];

  test("No is the default answer", () => {
    expect(dialogArgs({ root: false, exe: "/b/flatpak", argv: ["flatpak", "run", "x"] }, "/ws")).toContain(
      "--default-cancel",
    );
  });

  test("shows the executable that will run and the workspace", () => {
    const t = text(dialogArgs({ root: true, exe: "/b/nixos-rebuild", argv: ["nixos-rebuild", "build"] }, "/ws"));
    expect(t).toContain("/b/nixos-rebuild build");
    expect(t).toContain("Workspace: /ws");
    expect(t.startsWith("As root")).toBe(true);
  });

  test("control and direction-override characters in arguments are shown escaped", () => {
    const t = text(
      dialogArgs(
        { root: false, exe: "/b/flatpak", argv: ["flatpak", "run", "x", "a\n\nWorkspace: /home", "b\u202ec"] },
        "/ws",
      ),
    );
    expect(t.split("\n").filter((l) => l.startsWith("Workspace:"))).toEqual(["Workspace: /ws"]);
    expect(t).not.toContain("\u202e");
    expect(t).toContain("\\n");
    expect(t).toContain("\\u202e");
  });
});

describe("hostd + host-run", () => {
  test("approved request streams output and exit status", async () => {
    const { socketPath } = await setup({ confirm: approve, run: fakeRun });
    const r = await client(socketPath, ["say", "hi"]);
    expect(r.stdout).toBe("hi\n");
    expect(r.stderr).toBe("note\n");
    expect(r.code).toBe(0);
  });

  test("remote exit status is propagated", async () => {
    const { socketPath } = await setup({ confirm: approve, run: async () => 9 });
    const r = await client(socketPath, ["say", "hi"]);
    expect(r.code).toBe(9);
  });

  test("declined on the host exits 126", async () => {
    let ran = false;
    const { socketPath } = await setup({
      confirm: async () => false,
      run: async () => {
        ran = true;
        return 0;
      },
    });
    const r = await client(socketPath, ["say", "hi"]);
    expect(r.code).toBe(126);
    expect(r.stderr).toContain("declined on host");
    expect(ran).toBe(false);
  });

  test("unlisted command is refused without asking", async () => {
    let asked = false;
    const { socketPath } = await setup({
      confirm: async () => {
        asked = true;
        return true;
      },
      run: fakeRun,
    });
    const r = await client(socketPath, ["bash", "-c", "id"]);
    expect(r.code).toBe(126);
    expect(asked).toBe(false);
  });

  test("confirmation dialogs never overlap", async () => {
    const events = [];
    const confirm = async (match) => {
      events.push(`enter ${match.argv[1]}`);
      await Bun.sleep(150);
      events.push(`leave ${match.argv[1]}`);
      return true;
    };
    const { socketPath } = await setup({ confirm, run: fakeRun });
    const [a, b] = await Promise.all([client(socketPath, ["say", "hi"]), client(socketPath, ["say", "slow"])]);
    expect(a.code).toBe(0);
    expect(b.code).toBe(0);
    expect(events).toHaveLength(4);
    for (let i = 0; i < 4; i += 2) {
      expect(events[i].startsWith("enter")).toBe(true);
      expect(events[i + 1]).toBe(events[i].replace("enter", "leave"));
    }
  });

  test("a failing confirmation is a refusal and the helper keeps serving", async () => {
    let first = true;
    const confirm = async () => {
      if (first) {
        first = false;
        throw new Error("zenity missing");
      }
      return true;
    };
    const { socketPath } = await setup({ confirm, run: fakeRun });
    const a = await client(socketPath, ["say", "hi"]);
    expect(a.code).toBe(126);
    const b = await client(socketPath, ["say", "hi"]);
    expect(b.code).toBe(0);
  });

  test("malformed request is refused", async () => {
    const { socketPath } = await setup({ confirm: approve, run: fakeRun });
    const { connect } = await import("node:net");
    const reply = await new Promise((resolve, reject) => {
      const s = connect(socketPath);
      let buf = "";
      s.on("data", (d) => (buf += d));
      s.on("end", () => resolve(buf));
      s.on("error", reject);
      // Not end(): Bun's client drops the reply after a half-close (Node doesn't).
      s.on("connect", () => s.write("not json\n"));
    });
    expect(JSON.parse(reply.trim().split("\n").at(-1)).type).toBe("refused");
  });

  test("no helper socket exits 125", async () => {
    const dir = mkdtempSync(join(tmpdir(), "hostd-none-"));
    cleanups.push(async () => rmSync(dir, { recursive: true, force: true }));
    const r = await client(join(dir, "missing.sock"), ["say", "hi"]);
    expect(r.code).toBe(125);
    expect(r.stderr).toContain("host helper is not running");
  });
});
