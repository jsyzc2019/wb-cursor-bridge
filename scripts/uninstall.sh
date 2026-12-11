#!/usr/bin/env bash
# Removes wb-cursor-bridge from this macOS / POSIX machine.
set -euo pipefail

INSTALL_DIR="${HOME}/.local/share/wb-cursor-bridge"
STATE_DIR="${HOME}/.local/state/wb-cursor-bridge"
PURGE=0

usage() {
  cat <<'EOF'
Usage: uninstall.sh [options]

Options:
  --install-dir <path>  Install directory (default: ~/.local/share/wb-cursor-bridge).
  --state-dir <path>    State directory (default: ~/.local/state/wb-cursor-bridge).
  --purge               Also remove state directory (job index, logs, patches).
  -h, --help            Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --install-dir) INSTALL_DIR="${2:-}"; shift 2 ;;
    --state-dir)   STATE_DIR="${2:-}"; shift 2 ;;
    --purge)       PURGE=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *) echo "[fail] Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

step() { printf '==> %s\n' "$1"; }
ok()   { printf '    [ok] %s\n' "$1"; }
warn() { printf '    [warn] %s\n' "$1"; }

safe_rm_dir() {
  local dir="$1"
  if [[ -z "$dir" || ! -d "$dir" ]]; then
    return 0
  fi
  local abs
  abs="$(cd "$dir" && pwd)"
  case "$abs" in
    "/"|"$HOME"|"$HOME/Desktop"|"$HOME/Documents"|"$HOME/Downloads")
      warn "Refusing to remove protected path: $abs"
      return 1
      ;;
  esac
  rm -rf "$abs"
  ok "Removed $abs"
}

step "Stopping any running wb-cursor-bridge processes"
if command -v pkill >/dev/null 2>&1; then
  pkill -f "wb-cursor-bridge/(lib/index.mjs|dist/index.js)" 2>/dev/null || true
fi
ok "Process check complete"

step "Removing MCP registrations"
NODE_BIN="$(command -v node || true)"
if [[ -n "$NODE_BIN" ]]; then
  "$NODE_BIN" <<'NODE_EOF'
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const home = os.homedir();
const targets = [
  path.join(home, '.workbuddy', 'mcp.json'),
  path.join(home, '.codebuddy', '.mcp.json'),
  path.join(home, '.cursor', 'mcp.json'),
];

for (const file of targets) {
  if (!fs.existsSync(file)) continue;
  try {
    const raw = fs.readFileSync(file, 'utf8');
    const data = JSON.parse(raw);
    if (!data.mcpServers || typeof data.mcpServers !== 'object') continue;
    let changed = false;
    for (const key of ['wb-cursor-bridge', 'cursor-bridge']) {
      if (key in data.mcpServers) {
        delete data.mcpServers[key];
        changed = true;
      }
    }
    if (changed) {
      fs.writeFileSync(file, JSON.stringify(data, null, 2) + '\n', 'utf8');
      console.log(`    [ok] Removed entry from ${file}`);
    }
  } catch (err) {
    console.error(`    [warn] Skipped ${file}: ${err.message}`);
  }
}
NODE_EOF
else
  warn "Node.js not found; please remove 'wb-cursor-bridge' manually from ~/.workbuddy/mcp.json"
fi

step "Removing install directory"
safe_rm_dir "$INSTALL_DIR"

if [[ "$PURGE" -eq 1 ]]; then
  step "Purging state directory"
  safe_rm_dir "$STATE_DIR"
else
  ok "Kept state directory at $STATE_DIR (pass --purge to delete)"
fi

echo ""
echo "Uninstall complete."
