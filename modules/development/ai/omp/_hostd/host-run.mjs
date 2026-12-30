// host-run <argv...>: asks this launch's host helper (OMP_HOSTD_SOCKET) to run an
// allowlisted command on the host, after confirmation there. Streams its output.
// Exit: the remote status; 126 refused or declined; 125 helper unreachable.
import { connect } from "node:net";

const argv = process.argv.slice(2);
if (argv.length === 0) {
  console.error("usage: host-run <command> [args...]  (allowlisted host commands; see the omp README)");
  process.exit(2);
}

const unreachable = (detail) => {
  console.error(`host-run: the host helper is not running (${detail}); start omp with the hostHelper bridge on`);
  process.exit(125);
};

const socketPath = process.env.OMP_HOSTD_SOCKET;
if (!socketPath) unreachable("OMP_HOSTD_SOCKET is not set");

let buf = "";
let finished = false;
const socket = connect(socketPath);
socket.on("error", (err) => {
  if (!finished) unreachable(err.code ?? err.message);
});
socket.on("connect", () => socket.write(`${JSON.stringify({ argv })}\n`));
socket.on("data", (chunk) => {
  buf += chunk;
  let nl = buf.indexOf("\n");
  while (nl !== -1) {
    const msg = JSON.parse(buf.slice(0, nl));
    buf = buf.slice(nl + 1);
    if (msg.type === "stdout") process.stdout.write(Buffer.from(msg.data, "base64"));
    else if (msg.type === "stderr") process.stderr.write(Buffer.from(msg.data, "base64"));
    else if (msg.type === "refused") {
      finished = true;
      console.error(`host-run: refused: ${msg.reason}`);
      process.exitCode = 126;
    } else if (msg.type === "exit") {
      finished = true;
      process.exitCode = msg.code;
    }
    nl = buf.indexOf("\n");
  }
});
socket.on("close", () => {
  if (!finished) {
    console.error("host-run: the host helper closed the connection without a result");
    process.exitCode = 125;
  }
});
