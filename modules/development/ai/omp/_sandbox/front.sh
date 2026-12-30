#!/usr/bin/env bash
# Host-side front of the sandboxed `omp` (and `omp-jail-shell`). Applies the
# launch-directory rules, prepares a private run dir for this launch (bind
# placeholders, an optional filtered D-Bus proxy for notifications, an optional
# host helper), then runs the inner agent-sandbox launcher and cleans up after it.
# Configured entirely through OMP_FRONT_* (set by the Nix wrapper); exports
# OMP_JAIL_* for the inner launcher's bind paths and environment.
# Exit codes: 2 refused launch directory, 3 preflight failure, else the jail's.
set -euo pipefail

name=${OMP_FRONT_NAME:-omp}

die() {
  local code=$1
  shift
  printf '%s: %s\n' "$name" "$*" >&2
  exit "$code"
}

# --- launch directory -------------------------------------------------------
here=$(pwd -P)
# The jail's workspace is $PWD: make it the physical directory.
cd "$here"
home=$(cd "$HOME" && pwd -P)
if [ "$here" = "$home" ] || [ "$here" = / ] || [[ $home == "$here"/* ]]; then
  die 2 "refusing to start the sandbox in $here; cd into a project, or use omp-host"
fi
scratch_root=$(cd "${OMP_FRONT_SCRATCH_ROOT:-/tmp}" && pwd -P)
if [ "$here" = "$scratch_root" ]; then
  here=$(mktemp -d "$scratch_root/omp-scratch.XXXXXX")
  cd "$here"
  printf '%s: scratch directory %s\n' "$name" "$here" >&2
fi
if ! git -C "$here" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  printf '%s: %s is not a git work tree; git hooks of repositories under it are writable in this session\n' \
    "$name" "$here" >&2
fi

# --- preflight ----------------------------------------------------------------
[ -x "${OMP_FRONT_REAL-}" ] || die 3 "omp binary ${OMP_FRONT_REAL-} is missing; run omp-host (or wait for the omp-install service)"
userns=$(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo 0)
[ "$userns" -gt 0 ] || die 3 "user namespaces are disabled, the sandbox can't start; use omp-host"
[ -n "${XDG_RUNTIME_DIR-}" ] || die 3 "XDG_RUNTIME_DIR is not set, the sandbox can't start; use omp-host"
# agent-sandbox refuses these itself, without naming omp-host.
if grep -q '^NoNewPrivs:[[:space:]]*1' "${OMP_FRONT_PROC_STATUS:-/proc/self/status}"; then
  die 3 "no_new_privs is set (editor or Flatpak terminal, systemd unit, omp's own tools), the sandbox can't start; use another terminal or omp-host"
fi

# --- paths the jail binds must exist --------------------------------------------
while IFS= read -r rel; do
  [ -n "$rel" ] && mkdir -p "$HOME/$rel"
done <<<"${OMP_FRONT_HOME_DIRS-}"
while IFS=$'\t' read -r rel kind; do
  [ -n "$rel" ] || continue
  f="$HOME/$rel"
  if [ ! -e "$f" ] && [ ! -L "$f" ]; then
    mkdir -p "$(dirname "$f")"
    if [ "$kind" = json ]; then printf '{}\n' >"$f"; else : >"$f"; fi
  fi
done <<<"${OMP_FRONT_HOME_FILES-}"

# --- per-launch run dir -----------------------------------------------------------
mkdir -p "$XDG_RUNTIME_DIR/omp-jail"
export OMP_JAIL_RUN="$XDG_RUNTIME_DIR/omp-jail/$$"
rm -rf "$OMP_JAIL_RUN"
mkdir -m 700 "$OMP_JAIL_RUN" "$OMP_JAIL_RUN/empty"
: >"$OMP_JAIL_RUN/none"

pids=()
# shellcheck disable=SC2329 # invoked from the EXIT trap
cleanup() {
  local p
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
  for p in "${pids[@]}"; do wait "$p" 2>/dev/null || true; done
  rm -rf "$OMP_JAIL_RUN"
}
trap cleanup EXIT

has_bridge() { [[ " ${OMP_FRONT_BRIDGES-} " == *" $1 "* ]]; }

# Waits up to 2 s for a socket to appear.
wait_socket() {
  for _ in $(seq 20); do
    [ -S "$1" ] && return 0
    sleep 0.1
  done
  return 1
}

none="$OMP_JAIL_RUN/none"
empty="$OMP_JAIL_RUN/empty"
export OMP_JAIL_HERDR_SOCKET="$none" OMP_JAIL_1PASSWORD_SOCKET="$none" OMP_JAIL_GH_CONFIG="$empty" OMP_JAIL_SSH_DIR="$empty"
export OMP_JAIL_GIT_CREDENTIALS="$none" OMP_JAIL_DBUS_ADDRESS="unix:path=$none" OMP_JAIL_HOSTD_SOCKET="$none"

if has_bridge herdr && [ -S "${HERDR_SOCKET_PATH-}" ]; then
  OMP_JAIL_HERDR_SOCKET=$HERDR_SOCKET_PATH
fi
if has_bridge onepassword && [ -S "$HOME/.1password/agent.sock" ]; then
  OMP_JAIL_1PASSWORD_SOCKET="$HOME/.1password/agent.sock"
fi
gh_dir=${GH_CONFIG_DIR:-$HOME/.config/gh}
if has_bridge gh && [ -d "$gh_dir" ]; then
  OMP_JAIL_GH_CONFIG=$gh_dir
fi
if has_bridge gitcredentials && [ -f "${OMP_FRONT_GIT_CREDENTIALS-}" ]; then
  OMP_JAIL_GIT_CREDENTIALS=$(readlink -f "$OMP_FRONT_GIT_CREDENTIALS")
fi
if has_bridge ssh && [ -d "$HOME/.ssh" ]; then
  OMP_JAIL_SSH_DIR="$HOME/.ssh"
fi
if has_bridge ssh; then
  # ssh refuses a config whose owner shows up as `nobody` in the jail's user
  # namespace (home-manager's store symlink); the jail's ssh wrapper reads this copy.
  if [ -r "$HOME/.ssh/config" ]; then cat "$HOME/.ssh/config" >"$OMP_JAIL_RUN/ssh_config"; else : >"$OMP_JAIL_RUN/ssh_config"; fi
fi

# Protected only when present: VAR<TAB>path relative to $HOME, exported as the
# path or as the placeholder (never created on the host).
while IFS=$'\t' read -r var rel; do
  [ -n "$var" ] || continue
  if [ -e "$HOME/$rel" ]; then export "$var=$HOME/$rel"; else export "$var=$none"; fi
done <<<"${OMP_FRONT_OPTIONAL_FILES-}"

if has_bridge notifications && [ -n "${DBUS_SESSION_BUS_ADDRESS-}" ] && [ -x "${OMP_FRONT_DBUS_PROXY-}" ]; then
  "$OMP_FRONT_DBUS_PROXY" "$DBUS_SESSION_BUS_ADDRESS" "$OMP_JAIL_RUN/bus" \
    --filter --talk=org.freedesktop.Notifications </dev/null &
  pids+=("$!")
  if wait_socket "$OMP_JAIL_RUN/bus"; then
    OMP_JAIL_DBUS_ADDRESS="unix:path=$OMP_JAIL_RUN/bus"
  else
    printf '%s: notification proxy did not start; desktop notifications are off\n' "$name" >&2
  fi
fi

if has_bridge hosthelper && [ -n "${OMP_FRONT_HOSTD-}" ]; then
  # Own session: its confirmation dialogs and run0 prompts never touch this terminal.
  setsid "$OMP_FRONT_HOSTD" --socket "$OMP_JAIL_RUN/hostd.sock" --workspace "$here" </dev/null &
  pids+=("$!")
  if wait_socket "$OMP_JAIL_RUN/hostd.sock"; then
    OMP_JAIL_HOSTD_SOCKET="$OMP_JAIL_RUN/hostd.sock"
  else
    printf '%s: host helper did not start; host-run is unavailable\n' "$name" >&2
  fi
fi

# Defined (maybe empty) so the inner launcher's env expressions never hit an unset variable.
for v in ${OMP_FRONT_FORWARD_VARS-}; do
  export "$v=${!v-}"
done

# --- run the jail -------------------------------------------------------------------
# A background job with the terminal as stdin (still in the terminal's foreground
# process group, so the TUI works) instead of a plain foreground command, so a
# TERM/HUP sent to this script is forwarded at once rather than after the jail exits.
# The subshell restores SIGINT/SIGQUIT, which a non-interactive shell's background
# job would otherwise start (and pass down to everything in the jail) ignored.
interrupted=0
(
  trap - INT QUIT
  exec "$OMP_FRONT_JAIL" "$@"
) <&0 &
jail=$!
trap 'interrupted=1; kill -TERM "$jail" 2>/dev/null || true' TERM HUP
# Ctrl-C reaches the whole process group; omp handles it, this script only waits.
trap 'interrupted=1' INT QUIT
while :; do
  interrupted=0
  status=0
  wait "$jail" || status=$?
  [ "$interrupted" = 1 ] || break
done
exit "$status"
