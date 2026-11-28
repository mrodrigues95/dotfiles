#!/usr/bin/env bash
# mise bootstrap task: whatever the declarative phases can't express.
# Runs on every `mise bootstrap`, so every step must be repeat-safe
# ([tools] node/jq/zig/pi are already on PATH when it runs).
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"

step_pi() {
  if ! command -v pi >/dev/null 2>&1; then
    echo "--> pi: CLI not on PATH (mise [tools] should provide it); skipping packages"
    return
  fi

  echo "--> pi: checking extension packages"
  while IFS= read -r PI_PKG; do
    [ -n "$PI_PKG" ] || continue
    echo "    pi install $PI_PKG"
    pi install "$PI_PKG" || echo "    WARNING: package install failed for $PI_PKG (pi retries at startup)"
  done < <(jq -r '.packages[]? // empty' "$REPO_ROOT/home/.pi/agent/settings.json" 2>/dev/null)
}

step_node_pty() {
  # The plannotator extension pulls in node-pty (a native module with no Linux
  # prebuild); rebuild it only when it actually fails to load.
  node_pty_ok() {
    node -e "require(process.env.HOME + '/.pi/agent/npm/node_modules/node-pty')" >/dev/null 2>&1
  }
  if ! command -v node >/dev/null 2>&1; then
    echo "--> node-pty: node not on PATH, skipping"
    return
  fi
  if node_pty_ok; then
    echo "--> node-pty loads OK, skipping"
    return
  fi
  if [ "$(uname -s)" != "Linux" ]; then
    echo "--> WARNING: node-pty failed to load. Ensure Xcode Command Line Tools: xcode-select --install"
    return
  fi
  echo "--> node-pty broken; checking toolchain and rebuilding with zig ..."
  if ! command -v make >/dev/null 2>&1 || { ! command -v g++ >/dev/null 2>&1 && ! command -v clang++ >/dev/null 2>&1; }; then
    echo "    WARNING: no C toolchain (expected from [bootstrap.packages] apt:build-essential); run: mise bootstrap"
    return
  fi
  if ! command -v zig >/dev/null 2>&1; then
    echo "    WARNING: zig not on PATH (mise [tools] should provide it); cannot rebuild"
    return
  fi
  GLIBC_VER="$(getconf GNU_LIBC_VERSION | awk '{print $2}')"
  [ -n "$GLIBC_VER" ] || GLIBC_VER="2.39"
  if (
    cd "$HOME/.pi/agent/npm/node_modules/node-pty" && \
    CC="zig cc -target x86_64-linux-gnu.$GLIBC_VER" \
    CXX="zig c++ -target x86_64-linux-gnu.$GLIBC_VER" \
    npm rebuild node-pty
  ) && node_pty_ok; then
    echo "    node-pty rebuilt and loads OK"
  else
    echo "    WARNING: node-pty still broken; pi will retry at startup"
  fi
}

step_windows_sync() {
  # WSL only: native Windows apps cannot follow Linux symlinks, so copy their
  # config across. Rex's server runs on Windows and reads %APPDATA%\rex\init.lua.
  [ "$(uname -s)" = "Linux" ] || return 0
  command -v cmd.exe >/dev/null 2>&1 || return 0
  local appdata
  appdata="$(cd /mnt/c && cmd.exe /c 'echo %APPDATA%' 2>/dev/null | tr -d '\r')"
  appdata="$(wslpath -u "$appdata" 2>/dev/null || true)"
  if [ -z "$appdata" ] || [ ! -d "$appdata" ]; then
    echo "    WARNING: could not detect %APPDATA%; copy zed settings.json + rex/init.lua manually"
    return
  fi
  mkdir -p "$appdata/Zed" "$appdata/rex"
  cp "$REPO_ROOT/home/.config/zed/settings.json" "$appdata/Zed/settings.json"
  cp "$REPO_ROOT/home/.config/rex/init.lua" "$appdata/rex/init.lua"
  echo "--> synced zed + rex config to Windows side"
}

step_rex() {
  # Rex is a beta with no package to install from, so only check for it.
  # On WSL the app and server are Windows-side: link rex.exe into PATH for the
  # rex agent skill (REX_BLOCK reaches WSL via WSLENV).
  local exe
  if [ "$(uname -s)" = "Linux" ] && command -v cmd.exe >/dev/null 2>&1; then
    for exe in /mnt/c/Users/*/AppData/Local/Superlogical/Rex/rex.exe; do
      [ -x "$exe" ] || continue
      mkdir -p "$HOME/.local/bin"
      ln -sfn "$exe" "$HOME/.local/bin/rex"
      echo "--> rex: ~/.local/bin/rex -> $exe"
      break
    done
  fi
  if ! command -v rex >/dev/null 2>&1; then
    echo "--> WARNING: Rex not installed. Install it from https://www.superlogical.com/rex/docs/installation"
    echo "    (beta: downloads need a Discord login), then rerun bootstrap."
    return
  fi
  # The server reads init.lua at start and doesn't watch it; no server = nothing to reload.
  rex --autostart=false config reload >/dev/null 2>&1 \
    && echo "--> rex: config reloaded" \
    || echo "--> rex: server not running; init.lua loads when it starts"
  if [ "$(uname -s)" = "Linux" ]; then
    echo "    First run on a new PC: Rex Settings > default shell = command 'wsl.exe --cd ~'"
    echo "    (plain wsl.exe inherits the Windows cwd and opens in /mnt/c/Users/<you>)"
  fi
}

step_pi
step_node_pty
step_windows_sync
step_rex
echo "--> bootstrap task done"
