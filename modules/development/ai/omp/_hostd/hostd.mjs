// Host helper: runs a few Nix-allowlisted commands on the host for one sandboxed
// omp launch. Started by the jail's front launcher with that launch's workspace;
// listens on a unix socket inside the launch's private run dir.
//
// Protocol: one request per connection, a JSON line {"argv": [...]}. Replies are
// JSON lines: {"type":"stdout"|"stderr","data":<base64>} ... {"type":"exit","code":N},
// or a single {"type":"refused","reason":string}.
//
// The jail can talk to the socket directly, so the allowlist and the confirmation
// both happen here, on the host. Confirmations are serialized: one dialog at a time.
import { spawn } from "node:child_process";
import { readFileSync, rmSync } from "node:fs";
import { createServer } from "node:net";
import { constants } from "node:os";
import { parseArgs } from "node:util";
import { matchRequest } from "./policy.mjs";

const MAX_REQUEST = 64 * 1024;

// Control, format (bidi overrides, zero-width) and line/paragraph separators would
// let an argument fake or hide parts of the dialog: shown as \n / \uXXXX escapes.
const HIDDEN = /[\p{Cc}\p{Cf}\u2028\u2029]/gu;
const escapeHidden = (s) =>
  s.replace(HIDDEN, (c) => (c === "\n" ? "\\n" : `\\u${c.codePointAt(0).toString(16).padStart(4, "0")}`));
const shellQuote = (s) =>
  /^[A-Za-z0-9_@%+=:,./-]+$/.test(s) ? s : `'${escapeHidden(s).replaceAll("'", `'\\''`)}'`;

// The command exactly as it will run: the policy's executable, then the arguments.
const displayArgv = (match) => [match.exe, ...match.argv.slice(1)];

// The confirmation dialog: exact command and workspace, No as the default answer.
export function dialogArgs(match, workspace) {
  const text = `${match.root ? "As root: " : ""}${displayArgv(match).map(shellQuote).join(" ")}\n\nWorkspace: ${escapeHidden(workspace)}`;
  return ["--question", "--default-cancel", "--title", "omp host helper", "--no-markup", "--text", text];
}

// Default confirmation: a host desktop dialog.
export function zenityConfirm(match, workspace) {
  return new Promise((resolve) => {
    const p = spawn("zenity", dialogArgs(match, workspace), { stdio: "ignore" });
    p.on("error", () => resolve(false));
    p.on("close", (code) => resolve(code === 0));
  });
}

// The policy's executable runs, never a PATH lookup: the user's PATH may hold
// workspace directories (.venv/bin, node_modules/.bin) the jail can write. Root
// templates go through the policy's run0.
export function commandArgv(match, run0) {
  const argv = displayArgv(match);
  return match.root ? [run0, "--", ...argv] : argv;
}

// Default runner (run0 asks the desktop polkit agent: own session, no tty).
export function spawnRun(workspace, run0) {
  return (match, emit) =>
    new Promise((resolve) => {
      const argv = commandArgv(match, run0);
      const p = spawn(argv[0], argv.slice(1), {
        cwd: workspace,
        stdio: ["ignore", "pipe", "pipe"],
        detached: true,
      });
      p.stdout.on("data", (d) => emit("stdout", d));
      p.stderr.on("data", (d) => emit("stderr", d));
      p.on("error", (err) => {
        emit("stderr", Buffer.from(`host helper: ${err.message}\n`));
        resolve(127);
      });
      p.on("close", (code, signal) => resolve(code ?? 128 + (constants.signals[signal] ?? 0)));
    });
}

export async function startHostd({ socketPath, workspace, policy, confirm, run }) {
  let queue = Promise.resolve();
  // Runs fn after every earlier confirmation has settled.
  const serialized = (fn) => {
    const result = queue.then(fn, fn);
    queue = result.then(
      () => {},
      () => {},
    );
    return result;
  };

  const handle = async (socket, line) => {
    const send = (msg) => {
      if (!socket.destroyed) socket.write(`${JSON.stringify(msg)}\n`);
    };
    let argv;
    try {
      argv = JSON.parse(line).argv;
    } catch {
      return send({ type: "refused", reason: "malformed request" });
    }
    const match = matchRequest(argv, policy, workspace);
    if (!match.ok) return send({ type: "refused", reason: match.reason });
    let approved = false;
    try {
      approved = await serialized(() => confirm(match, workspace));
    } catch (err) {
      return send({ type: "refused", reason: `confirmation failed on host: ${err.message}` });
    }
    if (!approved) return send({ type: "refused", reason: "declined on host" });
    const code = await run(match, (type, data) => send({ type, data: Buffer.from(data).toString("base64") }));
    send({ type: "exit", code });
  };

  // Half-open: a client may send its request and shut down its write side
  // (`socat`, `nc -N`) and still get the reply; the handler ends the connection.
  const server = createServer({ allowHalfOpen: true }, (socket) => {
    let buf = "";
    let done = false;
    socket.on("error", () => {});
    socket.on("data", (chunk) => {
      if (done) return;
      buf += chunk;
      const nl = buf.indexOf("\n");
      if (nl === -1 && buf.length <= MAX_REQUEST) return;
      done = true;
      const line = nl === -1 ? "" : buf.slice(0, nl);
      handle(socket, line).finally(() => socket.end());
    });
    socket.on("end", () => {
      if (done) return;
      done = true;
      handle(socket, buf).finally(() => socket.end());
    });
  });

  rmSync(socketPath, { force: true });
  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(socketPath, resolve);
  });

  return {
    close: () =>
      new Promise((resolve) => {
        server.close(() => resolve());
        rmSync(socketPath, { force: true });
      }),
  };
}

if (import.meta.main) {
  const { values } = parseArgs({
    options: {
      socket: { type: "string" },
      workspace: { type: "string" },
      policy: { type: "string" },
    },
  });
  if (!values.socket || !values.workspace || !values.policy) {
    console.error("usage: hostd --socket <path> --workspace <dir> --policy <file.json>");
    process.exit(2);
  }
  const policy = JSON.parse(readFileSync(values.policy, "utf8"));
  const daemon = await startHostd({
    socketPath: values.socket,
    workspace: values.workspace,
    policy,
    confirm: zenityConfirm,
    run: spawnRun(values.workspace, policy.run0),
  });
  for (const sig of ["SIGTERM", "SIGINT", "SIGHUP"]) {
    process.on(sig, () => daemon.close().then(() => process.exit(0)));
  }
}
