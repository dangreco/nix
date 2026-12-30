// Host helper allowlist: a request (argv) is accepted only when it matches one of
// the Nix-declared argv templates exactly. Tokens:
//   {lit: s}          the argument equals s
//   {oneOf: [s...]}   the argument is one of the listed strings
//   {flakeRef: true}  `<path>#<host>`, where <path> resolves (symlinks included)
//                     to the workspace or a directory inside it; the matched argv
//                     carries the resolved absolute path
// `rest: true` lets trailing arguments through unchanged. `exe` is the absolute
// path that runs in place of argv[0] (never a PATH lookup).
import { realpathSync } from "node:fs";
import { resolve, sep } from "node:path";

const FLAKE_REF = /^([^#]+)#([A-Za-z0-9_-]+)$/;

function realpathOrNull(path) {
  try {
    return realpathSync(path);
  } catch {
    return null;
  }
}

function matchFlakeRef(arg, workspace) {
  const m = FLAKE_REF.exec(arg);
  if (!m) return null;
  const root = realpathOrNull(workspace);
  const path = realpathOrNull(resolve(workspace, m[1]));
  if (!root || !path) return null;
  if (path !== root && !path.startsWith(root + sep)) return null;
  return `${path}#${m[2]}`;
}

function matchTemplate(template, argv, workspace) {
  const { argv: tokens, rest } = template;
  if (argv.length < tokens.length || (!rest && argv.length !== tokens.length)) return null;
  const out = [];
  for (const [i, token] of tokens.entries()) {
    const arg = argv[i];
    if ("lit" in token) {
      if (arg !== token.lit) return null;
      out.push(arg);
    } else if ("oneOf" in token) {
      if (!token.oneOf.includes(arg)) return null;
      out.push(arg);
    } else if (token.flakeRef) {
      const ref = matchFlakeRef(arg, workspace);
      if (!ref) return null;
      out.push(ref);
    } else {
      return null;
    }
  }
  return [...out, ...argv.slice(tokens.length)];
}

/**
 * @returns {{ok: true, name: string, root: boolean, exe: string, argv: string[]} | {ok: false, reason: string}}
 */
export function matchRequest(argv, policy, workspace) {
  if (!Array.isArray(argv) || argv.length === 0 || !argv.every((a) => typeof a === "string")) {
    return { ok: false, reason: "request must be a non-empty list of strings" };
  }
  for (const template of policy.templates) {
    const matched = matchTemplate(template, argv, workspace);
    if (matched) {
      return { ok: true, name: template.name, root: Boolean(template.root), exe: template.exe, argv: matched };
    }
  }
  return { ok: false, reason: `not on the host helper allowlist: ${argv.join(" ")}` };
}
