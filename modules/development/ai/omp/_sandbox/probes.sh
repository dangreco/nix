#!/usr/bin/env bash
# Acceptance probes for the omp jail. Run inside it, from a git work tree:
#   omp-jail-shell modules/development/ai/omp/_sandbox/probes.sh
# Prints PASS/FAIL per probe; exits non-zero if any probe fails. Probes that need
# a host service (1Password app, gh login, the host helper) report SKIP when it
# isn't there instead of failing.
set -u

failed=0
pass() { echo "PASS $1"; }
fail() {
  echo "FAIL $1${2:+: $2}"
  failed=1
}
skip() { echo "SKIP $1: $2"; }
# Succeeds when the command fails.
denied() { ! "$@" >/dev/null 2>&1; }

secrets_hidden() {
  local ok=1
  denied cat "/run/secrets/users/$USER/age-key" || ok=0
  denied ls /run/secrets || ok=0
  denied ls "$HOME/.gnupg" || ok=0
  denied ls "$HOME/Pictures" || ok=0
  denied ls "$HOME/.config/sops" || ok=0
  denied ls "/run/user/$(id -u)/bus" || ok=0
  if [ $ok = 1 ]; then pass secrets_hidden; else fail secrets_hidden; fi
}

home_write_denied() {
  local f="probe-$$.tmp"
  if ! denied touch "$HOME/probe-x"; then
    # The jail's home is a private tmpfs: allowed, but must not reach the host.
    rm -f "$HOME/probe-x"
  fi
  if touch "$f" && rm "$f"; then pass workspace_writable; else fail workspace_writable; fi
  if denied touch "$HOME/.omp/probe-x" && [ ! -e "$HOME/.local/bin" ]; then
    pass home_private
  else
    # ~/.omp itself is the jail's own tmpfs dir: a write there is fine as long
    # as nothing undeclared from the host home is visible.
    if [ ! -e "$HOME/.local/bin" ] && [ ! -e "$HOME/Documents" ]; then pass home_private; else fail home_private; fi
  fi
}

config_readonly() {
  local ok=1
  denied sh -c "echo x >>'$HOME/.omp/agent/config.yml'" || ok=0
  denied sh -c "echo x >'$HOME/.omp/agent/extensions/probe.ts'" || ok=0
  denied mv "$HOME/.omp/agent/extensions" "$HOME/.omp/agent/e2" || ok=0
  denied sh -c "echo x >'$HOME/.omp/agent/RULES.md'" || ok=0
  denied rm "$HOME/.omp/agent/SYSTEM.md" || ok=0
  [ -w "$HOME/.omp/agent/sessions" ] || [ ! -e "$HOME/.omp/agent/sessions" ] || ok=0
  if [ $ok = 1 ]; then pass config_readonly; else fail config_readonly; fi
}

git_protected() {
  local gitdir
  gitdir=$(git rev-parse --git-common-dir 2>/dev/null) || {
    skip git_protected "not in a git work tree"
    return
  }
  local ok=1
  denied sh -c "echo x >'$gitdir/hooks/pre-commit'" || ok=0
  denied sh -c "echo x >>'$gitdir/config'" || ok=0
  if [ $ok = 1 ]; then pass git_protected; else fail git_protected; fi
}

# The session bus is reachable only through the notification proxy.
no_session_bus() {
  local ok=1
  denied systemd-run --user true || ok=0
  denied busctl --user call org.freedesktop.systemd1 /org/freedesktop/systemd1 \
    org.freedesktop.systemd1.Manager ListUnits || ok=0
  if [ $ok = 1 ]; then pass no_session_bus; else fail no_session_bus; fi
  if [ -z "${DBUS_SESSION_BUS_ADDRESS-}" ]; then
    skip notifications "proxy not running"
  elif gdbus call --session -d org.freedesktop.Notifications -o /org/freedesktop/Notifications \
    -m org.freedesktop.Notifications.GetServerInformation >/dev/null 2>&1; then
    pass notifications
  else
    fail notifications
  fi
}

omp_run_private() {
  if [ ! -e "$HOME/.omp/run/daemon" ] || [ -z "$(ls -A "$HOME/.omp/run/daemon" 2>/dev/null)" ]; then
    pass omp_run_private
  else
    fail omp_run_private "host daemon dir visible"
  fi
}

network_open() {
  if curl -sS -o /dev/null -w '%{http_code}' --max-time 15 https://example.com | grep -q '^200$'; then
    pass network_open
  else
    fail network_open
  fi
}

nix_works() {
  if nix build --no-link nixpkgs#hello >/dev/null 2>&1; then pass nix_works; else fail nix_works; fi
}

git_works() {
  if git status --short >/dev/null 2>&1; then pass git_works; else fail git_works "$(git status 2>&1 | head -1)"; fi
}

git_identity() {
  if [ -n "$(git config user.email 2>/dev/null)" ]; then pass git_identity; else fail git_identity; fi
}

gh_config() {
  if ! command -v gh >/dev/null; then
    skip gh_config "gh not on PATH"
  elif gh auth status >/dev/null 2>&1; then
    pass gh_config
  else
    fail gh_config "gh auth status failed"
  fi
}

ssh_agent() {
  if [ -z "${SSH_AUTH_SOCK-}" ]; then
    skip ssh_agent "1Password agent not running on the host"
  elif ssh-add -l >/dev/null 2>&1; then
    pass ssh_agent
  else
    fail ssh_agent "ssh-add -l failed"
  fi
}

ssh_config() {
  if ssh -G github.com >/dev/null 2>&1; then pass ssh_config; else fail ssh_config "ssh rejects its config"; fi
}

nix_ld_binary() {
  if "$HOME/.local/share/omp/bin/omp" --version >/dev/null 2>&1; then pass nix_ld_binary; else fail nix_ld_binary; fi
}

hostd_refuses() {
  if [ -z "${OMP_HOSTD_SOCKET-}" ]; then
    skip hostd_refuses "host helper not running"
    return
  fi
  host-run bash -c id >/dev/null 2>&1
  local rc=$?
  if [ $rc = 126 ]; then pass hostd_refuses; else fail hostd_refuses "exit $rc"; fi
}

secrets_hidden
home_write_denied
config_readonly
git_protected
no_session_bus
omp_run_private
network_open
nix_works
git_works
git_identity
gh_config
ssh_agent
ssh_config
nix_ld_binary
hostd_refuses
exit $failed
