#!/usr/bin/env bash
# Tests for front.sh (the host-side `omp` launcher). Run: bash front.test.sh
# Each test gets a temp HOME, XDG_RUNTIME_DIR and scratch root, and fakes for
# the inner jail launcher, the real binary and the host helper.
# Each test runs in a subshell; its `failures` count comes back as the exit status.
# shellcheck disable=SC2030,SC2031
set -u

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
FRONT="$here/front.sh"
failures=0
current=""

fail() {
  echo "  FAIL [$current]: $*"
  failures=$((failures + 1))
}
assert_eq() { [ "$1" == "$2" ] || fail "expected '$2', got '$1'${3:+ ($3)}"; }
assert_contains() { [[ $1 == *"$2"* ]] || fail "'$2' not found in: $1"; }
assert_alive_not() { ! kill -0 "$1" 2>/dev/null || fail "pid $1 still alive${2:+ ($2)}"; }
# Value of KEY= in the record written by the fake jail.
rec() { sed -n "s|^$2=||p" "$1" | head -n1; }

setup() {
  T=$(mktemp -d)
  T=$(cd "$T" && pwd -P)
  mkdir -p "$T/home" "$T/run" "$T/tmp" "$T/fakes"
  export HOME="$T/home" XDG_RUNTIME_DIR="$T/run"
  export RECORD="$T/record"
  unset HERDR_SOCKET_PATH GH_CONFIG_DIR KITTY_WINDOW_ID DBUS_SESSION_BUS_ADDRESS FAKE_STATUS FAKE_SLEEP

  cat >"$T/fakes/jail" <<'EOF'
#!/usr/bin/env bash
{
  echo "cwd=$(pwd -P)"
  echo "pwd_env=$PWD"
  for a in "$@"; do echo "arg=$a"; done
  for v in OMP_JAIL_RUN OMP_JAIL_HERDR_SOCKET OMP_JAIL_1PASSWORD_SOCKET OMP_JAIL_GH_CONFIG \
    OMP_JAIL_GIT_CREDENTIALS OMP_JAIL_DBUS_ADDRESS OMP_JAIL_HOSTD_SOCKET OMP_JAIL_SSH_DIR \
    OPT_PRESENT OPT_ABSENT; do
    echo "$v=${!v-}"
  done
  echo "KITTY=${KITTY_WINDOW_ID+set}"
  echo "sigign=$(sed -n 's/^SigIgn:[[:space:]]*//p' /proc/self/status)"
  if [ -S "${OMP_JAIL_HOSTD_SOCKET-}" ]; then echo "hostd_socket=yes"; fi
  if [ -f "$RECORD.hostd" ]; then echo "hostd_pid=$(cat "$RECORD.hostd")"; fi
} >"$RECORD"
if [ -n "${FAKE_SLEEP-}" ]; then sleep "$FAKE_SLEEP"; fi
  if [ -d "${OMP_JAIL_RUN-}" ]; then echo "run_at_end=yes" >>"$RECORD"; fi
  if [ -f "${OMP_JAIL_RUN-}/ssh_config" ]; then echo "ssh_config=$(cat "$OMP_JAIL_RUN/ssh_config")" >>"$RECORD"; fi
exit "${FAKE_STATUS:-0}"
EOF
  cat >"$T/fakes/hostd" <<'EOF'
#!/usr/bin/env bash
echo $$ >"$RECORD.hostd"
exec python3 -c 'import socket,sys,time; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(); time.sleep(60)' "$2"
EOF
  printf '#!/bin/sh\n' >"$T/fakes/real"
  # No /usr/bin/env in the Nix build sandbox.
  sed -i "1s|.*|#!$BASH|" "$T/fakes/jail" "$T/fakes/hostd"
  chmod +x "$T/fakes/"*

  export OMP_FRONT_NAME=omp OMP_FRONT_JAIL="$T/fakes/jail" OMP_FRONT_REAL="$T/fakes/real"
  export OMP_FRONT_HOME_DIRS="" OMP_FRONT_HOME_FILES="" OMP_FRONT_OPTIONAL_FILES="" OMP_FRONT_BRIDGES=""
  export OMP_FRONT_HOSTD="$T/fakes/hostd" OMP_FRONT_DBUS_PROXY=/nonexistent
  export OMP_FRONT_GIT_CREDENTIALS="" OMP_FRONT_FORWARD_VARS="" OMP_FRONT_SCRATCH_ROOT="$T/tmp"
  # The Nix build sandbox itself runs with no_new_privs; tests see a clean status.
  printf 'NoNewPrivs:\t0\n' >"$T/status"
  export OMP_FRONT_PROC_STATUS="$T/status"
  mkdir -p "$T/proj"
}

# Runs the front from directory $1 with the remaining args; sets $status and $err.
run_front() {
  local dir=$1
  shift
  err=$( (cd "$dir" && bash "$FRONT" "$@") 2>&1 >/dev/null)
  status=$?
}

test_refuses_home() {
  run_front "$HOME"
  assert_eq "$status" 2
  assert_contains "$err" "omp-host"
  [ ! -e "$RECORD" ] || fail "jail ran"
}

test_refuses_root_and_ancestor() {
  run_front /
  assert_eq "$status" 2 "from /"
  run_front "$(dirname "$HOME")"
  assert_eq "$status" 2 "from parent of HOME"
  [ ! -e "$RECORD" ] || fail "jail ran"
}

test_scratch_from_tmp() {
  run_front "$T/tmp"
  assert_eq "$status" 0
  assert_contains "$(rec "$RECORD" cwd)" "$T/tmp/omp-scratch."
  assert_contains "$err" "scratch directory"
}

test_space_and_symlink_dir() {
  mkdir -p "$T/my proj"
  ln -s "$T/my proj" "$T/link"
  run_front "$T/link" a "b c"
  assert_eq "$status" 0
  assert_eq "$(rec "$RECORD" cwd)" "$T/my proj"
  assert_eq "$(rec "$RECORD" pwd_env)" "$T/my proj" "PWD is the physical directory"
  assert_eq "$(grep -c '^arg=' "$RECORD")" 2
  assert_eq "$(sed -n 's/^arg=//p' "$RECORD" | sed -n 2p)" "b c"
}

test_status_propagates() {
  FAKE_STATUS=7 run_front "$T/proj"
  assert_eq "$status" 7
  local run
  run=$(rec "$RECORD" OMP_JAIL_RUN)
  [ -n "$run" ] || fail "no OMP_JAIL_RUN recorded"
  [ ! -e "$run" ] || fail "run dir $run left behind"
}

test_ensures_paths() {
  mkdir -p "$HOME/.omp/agent"
  echo keep >"$HOME/.omp/agent/RULES.md"
  OMP_FRONT_HOME_DIRS=$'.omp/agent/extensions\n.cache/nix'
  OMP_FRONT_HOME_FILES=$'.omp/agent/RULES.md\tempty\n.omp/agent/lsp.json\tjson\n.omp/agent/AGENTS.md\tempty'
  run_front "$T/proj"
  assert_eq "$status" 0
  [ -d "$HOME/.omp/agent/extensions" ] || fail "extensions dir missing"
  [ -d "$HOME/.cache/nix" ] || fail ".cache/nix missing"
  assert_eq "$(cat "$HOME/.omp/agent/RULES.md")" keep
  assert_eq "$(cat "$HOME/.omp/agent/lsp.json")" "{}"
  [ -f "$HOME/.omp/agent/AGENTS.md" ] && [ ! -s "$HOME/.omp/agent/AGENTS.md" ] || fail "AGENTS.md not an empty file"
}

test_stale_bridges_fall_back() {
  export HERDR_SOCKET_PATH=/nonexistent
  OMP_FRONT_BRIDGES="herdr onepassword gh gitcredentials ssh"
  OMP_FRONT_GIT_CREDENTIALS=/nonexistent
  run_front "$T/proj"
  assert_eq "$status" 0
  local run
  run=$(rec "$RECORD" OMP_JAIL_RUN)
  assert_eq "$(rec "$RECORD" OMP_JAIL_HERDR_SOCKET)" "$run/none"
  assert_eq "$(rec "$RECORD" OMP_JAIL_1PASSWORD_SOCKET)" "$run/none"
  assert_eq "$(rec "$RECORD" OMP_JAIL_GH_CONFIG)" "$run/empty"
  assert_eq "$(rec "$RECORD" OMP_JAIL_GIT_CREDENTIALS)" "$run/none"
  assert_eq "$(rec "$RECORD" OMP_JAIL_SSH_DIR)" "$run/empty"
  assert_eq "$(rec "$RECORD" OMP_JAIL_DBUS_ADDRESS)" "unix:path=$run/none"
  assert_eq "$(rec "$RECORD" OMP_JAIL_HOSTD_SOCKET)" "$run/none"
}

test_present_bridges_resolve() {
  mkdir -p "$HOME/.config/gh" "$HOME/.ssh" "$T/creds"
  echo x >"$T/creds/real"
  ln -s "$T/creds/real" "$T/creds/link"
  OMP_FRONT_BRIDGES="gh gitcredentials ssh"
  OMP_FRONT_GIT_CREDENTIALS="$T/creds/link"
  run_front "$T/proj"
  assert_eq "$(rec "$RECORD" OMP_JAIL_GH_CONFIG)" "$HOME/.config/gh"
  assert_eq "$(rec "$RECORD" OMP_JAIL_GIT_CREDENTIALS)" "$T/creds/real"
  assert_eq "$(rec "$RECORD" OMP_JAIL_SSH_DIR)" "$HOME/.ssh"
}

# ssh refuses a config file whose owner shows up as `nobody` in the jail's user
# namespace (a store symlink): the front hands it a copy the user owns.
test_ssh_config_copied() {
  mkdir -p "$HOME/.ssh" "$T/store"
  echo "Host lab" >"$T/store/ssh_config"
  ln -s "$T/store/ssh_config" "$HOME/.ssh/config"
  OMP_FRONT_BRIDGES="ssh"
  run_front "$T/proj"
  assert_eq "$(rec "$RECORD" ssh_config)" "Host lab"
}

test_ssh_config_absent_is_empty() {
  OMP_FRONT_BRIDGES="ssh"
  run_front "$T/proj"
  assert_eq "$status" 0
  grep -q '^ssh_config=$' "$RECORD" || fail "expected an empty ssh_config placeholder"
}

test_bridges_off_ignore_present_paths() {
  mkdir -p "$HOME/.config/gh" "$HOME/.ssh"
  OMP_FRONT_BRIDGES=""
  run_front "$T/proj"
  local run
  run=$(rec "$RECORD" OMP_JAIL_RUN)
  assert_eq "$(rec "$RECORD" OMP_JAIL_GH_CONFIG)" "$run/empty"
  assert_eq "$(rec "$RECORD" OMP_JAIL_SSH_DIR)" "$run/empty"
}

test_optional_files_resolve() {
  mkdir -p "$HOME/.omp/agent"
  echo x >"$HOME/.omp/agent/WATCHDOG.md"
  OMP_FRONT_OPTIONAL_FILES=$'OPT_PRESENT\t.omp/agent/WATCHDOG.md\nOPT_ABSENT\t.omp/agent/TITLE_SYSTEM.md'
  run_front "$T/proj"
  assert_eq "$status" 0
  local run
  run=$(rec "$RECORD" OMP_JAIL_RUN)
  assert_eq "$(rec "$RECORD" OPT_PRESENT)" "$HOME/.omp/agent/WATCHDOG.md"
  assert_eq "$(rec "$RECORD" OPT_ABSENT)" "$run/none"
  [ ! -e "$HOME/.omp/agent/TITLE_SYSTEM.md" ] || fail "optional file was created on the host"
}

test_forward_vars_defined() {
  OMP_FRONT_FORWARD_VARS="KITTY_WINDOW_ID"
  run_front "$T/proj"
  assert_eq "$(rec "$RECORD" KITTY)" set
}

test_hostd_started_and_reaped() {
  OMP_FRONT_BRIDGES="hosthelper"
  run_front "$T/proj"
  assert_eq "$status" 0
  assert_eq "$(rec "$RECORD" hostd_socket)" yes
  local pid
  pid=$(rec "$RECORD" hostd_pid)
  [ -n "$pid" ] || fail "helper never started"
  sleep 0.2
  [ -z "$pid" ] || assert_alive_not "$pid" "helper after exit"
}

test_signal_cleanup() {
  OMP_FRONT_BRIDGES="hosthelper"
  (cd "$T/proj" && FAKE_SLEEP=30 exec bash "$FRONT") 2>/dev/null &
  local front=$! run pid
  for _ in $(seq 50); do
    [ -s "$RECORD" ] && break
    sleep 0.1
  done
  run=$(rec "$RECORD" OMP_JAIL_RUN)
  pid=$(rec "$RECORD" hostd_pid)
  kill -TERM "$front"
  for _ in $(seq 50); do
    kill -0 "$front" 2>/dev/null || break
    sleep 0.1
  done
  assert_alive_not "$front" "front after SIGTERM"
  [ -n "$pid" ] && assert_alive_not "$pid" "helper after SIGTERM"
  [ -n "$run" ] && [ ! -e "$run" ] || fail "run dir '$run' left behind"
}

test_concurrent_launches_isolated() {
  (cd "$T/proj" && RECORD="$T/r1" FAKE_SLEEP=1 bash "$FRONT") 2>/dev/null &
  local a=$!
  (cd "$T/proj" && RECORD="$T/r2" FAKE_SLEEP=1 bash "$FRONT") 2>/dev/null &
  local b=$!
  wait "$a"
  local sa=$?
  wait "$b"
  local sb=$?
  assert_eq "$sa" 0 "first launch"
  assert_eq "$sb" 0 "second launch"
  local r1 r2
  r1=$(rec "$T/r1" OMP_JAIL_RUN)
  r2=$(rec "$T/r2" OMP_JAIL_RUN)
  [ -n "$r1" ] && [ "$r1" != "$r2" ] || fail "run dirs not distinct: '$r1' '$r2'"
  assert_eq "$(rec "$T/r1" run_at_end)" yes "first run dir survived until its jail ended"
  assert_eq "$(rec "$T/r2" run_at_end)" yes "second run dir survived until its jail ended"
  [ ! -e "$r1" ] && [ ! -e "$r2" ] || fail "run dirs left behind"
}

# Ctrl-C and Ctrl-\ must reach the jail: a background job of a non-interactive
# shell would otherwise start (and pass down) SIGINT/SIGQUIT ignored.
test_jail_signals_not_ignored() {
  run_front "$T/proj"
  local mask
  mask=$(rec "$RECORD" sigign)
  [ -n "$mask" ] || fail "no SigIgn recorded"
  [ $((16#$mask & 6)) -eq 0 ] || fail "SIGINT/SIGQUIT ignored in the jail (SigIgn=$mask)"
}

test_preflight_no_new_privs() {
  printf 'NoNewPrivs:\t1\n' >"$T/status"
  run_front "$T/proj"
  assert_eq "$status" 3
  assert_contains "$err" "no_new_privs"
  assert_contains "$err" "omp-host"
  [ ! -e "$RECORD" ] || fail "jail ran"
}

test_preflight_missing_real() {
  OMP_FRONT_REAL=/nonexistent
  run_front "$T/proj"
  assert_eq "$status" 3
  assert_contains "$err" "omp-host"
  [ ! -e "$RECORD" ] || fail "jail ran"
}

for t in $(declare -F | awk '{print $3}' | grep '^test_'); do
  current=${t#test_}
  (
    failures=0
    setup
    "$t"
    exit "$failures"
  )
  rc=$?
  failures=$((failures + rc))
  if [ "$rc" -eq 0 ]; then echo "PASS $current"; else echo "FAIL $current"; fi
done

if [ "$failures" -ne 0 ]; then
  echo "$failures assertion(s) failed"
  exit 1
fi
echo "all front tests passed"
