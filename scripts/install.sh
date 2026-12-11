#!/usr/bin/env bash
# One-command installer for wb-cursor-bridge (macOS / POSIX).
#
# Installs the bridge, verifies Node.js 18+, auto-detects the Cursor CLI,
# registers the stdio MCP server with WorkBuddy (and CodeBuddy / Cursor when
# present), and runs a self-check.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE_ROOTS=""
CURSOR_BIN=""
INSTALL_DIR="${HOME}/.local/share/wb-cursor-bridge"
STATE_DIR="${HOME}/.local/state/wb-cursor-bridge"
MAX_CONCURRENCY=4
TIMEOUT_SEC=900
ADD_TRUST=1
SKIP_MCP=0
NO_SELF_CHECK=0

usage() {
  cat <<'EOF'
Usage: install.sh [options]

Options:
  --workspace-roots <paths>   Colon-separated (:) list of allowed repo roots.
                              Omit to create and use ~/wb-cursor-bridge-workspace.
  --cursor-bin <path>         Absolute path to cursor-agent / agent CLI.
  --install-dir <path>        Install directory (default: ~/.local/share/wb-cursor-bridge).
  --state-dir <path>          State directory (default: ~/.local/state/wb-cursor-bridge).
  --max-concurrency <n>       Max concurrent jobs (default: 4).
  --timeout-sec <n>           Per-job timeout in seconds (default: 900).
  --no-trust                  Do not pass --trust in CURSOR_BRIDGE_EXTRA_ARGS.
  --skip-mcp                  Skip MCP config registration.
  --no-self-check             Skip post-install self-check.
  -h, --help                  Show this help message.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --workspace-roots) WORKSPACE_ROOTS="${2:-}"; shift 2 ;;
    --cursor-bin)      CURSOR_BIN="${2:-}"; shift 2 ;;
    --install-dir)     INSTALL_DIR="${2:-}"; shift 2 ;;
    --state-dir)       STATE_DIR="${2:-}"; shift 2 ;;
    --max-concurrency) MAX_CONCURRENCY="${2:-}"; shift 2 ;;
    --timeout-sec)     TIMEOUT_SEC="${2:-}"; shift 2 ;;
    --no-trust)        ADD_TRUST=0; shift ;;
    --skip-mcp)        SKIP_MCP=1; shift ;;
    --no-self-check)   NO_SELF_CHECK=1; shift ;;
    -h|--help)         usage; exit 0 ;;
    *) echo "[fail] Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

step() { printf '==> %s\n' "$1"; }
ok()   { printf '    [ok] %s\n' "$1"; }
warn() { printf '    [warn] %s\n' "$1"; }
fail() { printf '    [fail] %s\n' "$1" >&2; exit 1; }

# 1. Verify Node.js >= 18
step "Checking Node.js runtime"
NODE_BIN="$(command -v node || true)"
if [[ -z "$NODE_BIN" ]]; then
  fail "Node.js 18+ not found on PATH. Install Node.js first (e.g. brew install node)."
fi
NODE_MAJOR="$("$NODE_BIN" -p 'process.versions.node.split(".")[0]')"
if [[ "$NODE_MAJOR" -lt 18 ]]; then
  fail "Node.js 18+ is required (found $("$NODE_BIN" -v) at $NODE_BIN)."
fi
ok "Using $NODE_BIN ($("$NODE_BIN" -v))"

# 2. Detect Cursor CLI
step "Detecting Cursor CLI"
if [[ -z "$CURSOR_BIN" ]]; then
  for candidate in \
    "$(command -v cursor-agent 2>/dev/null || true)" \
    "$(command -v agent 2>/dev/null || true)" \
    "${HOME}/.local/bin/cursor-agent" \
    "${HOME}/.local/bin/agent" \
    "/opt/homebrew/bin/cursor-agent" \
    "/usr/local/bin/cursor-agent"
  do
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      CURSOR_BIN="$candidate"
      break
    fi
  done
fi

if [[ -n "$CURSOR_BIN" && -x "$CURSOR_BIN" ]]; then
  ok "Found Cursor CLI at $CURSOR_BIN"
else
  warn "Cursor CLI (cursor-agent / agent) not found. Install via: curl https://cursor.com/install -fsS | bash"
  CURSOR_BIN="${CURSOR_BIN:-cursor-agent}"
fi

# 3. Validate or create workspace roots
step "Validating workspace roots"
if [[ -z "$WORKSPACE_ROOTS" ]]; then
  DEFAULT_WS="${HOME}/wb-cursor-bridge-workspace"
  mkdir -p "$DEFAULT_WS"
  WORKSPACE_ROOTS="$DEFAULT_WS"
  ok "Using isolated default workspace: $WORKSPACE_ROOTS"
else
  IFS=':' read -r -a ROOTS_ARR <<< "$WORKSPACE_ROOTS"
  VALIDATED_ROOTS=()
  for r in "${ROOTS_ARR[@]}"; do
    [[ -z "$r" ]] && continue
    r="${r/#\~/$HOME}"
    if [[ ! -d "$r" ]]; then
      fail "Workspace root does not exist: $r"
    fi
    abs_r="$(cd "$r" && pwd -P)"
    VALIDATED_ROOTS+=("$abs_r")
  done
  if [[ ${#VALIDATED_ROOTS[@]} -eq 0 ]]; then
    fail "No valid workspace roots provided."
  fi
  WORKSPACE_ROOTS="$(IFS=':'; echo "${VALIDATED_ROOTS[*]}")"
  ok "Allowed workspace roots: $WORKSPACE_ROOTS"
fi

# 4. Install payload (supports both extracted release archive and source checkout)
step "Installing payload to $INSTALL_DIR"
mkdir -p "$INSTALL_DIR" "$STATE_DIR"

ENTRY_FILE=""
if [[ -f "${SCRIPT_DIR}/lib/index.mjs" ]]; then
  # Extracted release payload
  if [[ -f "${SCRIPT_DIR}/SHA256SUMS" ]] && command -v shasum >/dev/null 2>&1; then
    (cd "$SCRIPT_DIR" && shasum -a 256 -c SHA256SUMS >/dev/null)
    ok "Verified SHA256SUMS"
  fi
  mkdir -p "${INSTALL_DIR}/lib"
  cp "${SCRIPT_DIR}/lib/index.mjs" "${INSTALL_DIR}/lib/index.mjs"
  [[ -f "${SCRIPT_DIR}/VERSION" ]] && cp "${SCRIPT_DIR}/VERSION" "${INSTALL_DIR}/VERSION"
  [[ -f "${SCRIPT_DIR}/uninstall.sh" ]] && cp "${SCRIPT_DIR}/uninstall.sh" "${INSTALL_DIR}/uninstall.sh" && chmod +x "${INSTALL_DIR}/uninstall.sh"
  ENTRY_FILE="${INSTALL_DIR}/lib/index.mjs"
elif [[ -f "${SCRIPT_DIR}/../package.json" ]]; then
  # Source repository checkout
  REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
  if [[ ! -f "${REPO_ROOT}/dist/index.js" ]]; then
    step "Building TypeScript sources"
    (cd "$REPO_ROOT" && npm run build)
  fi
  cp -R "${REPO_ROOT}/dist" "${INSTALL_DIR}/"
  cp "${REPO_ROOT}/package.json" "${INSTALL_DIR}/package.json"
  if [[ -d "${REPO_ROOT}/node_modules" ]]; then
    cp -R "${REPO_ROOT}/node_modules" "${INSTALL_DIR}/"
  fi
  [[ -f "${SCRIPT_DIR}/uninstall.sh" ]] && cp "${SCRIPT_DIR}/uninstall.sh" "${INSTALL_DIR}/uninstall.sh" && chmod +x "${INSTALL_DIR}/uninstall.sh"
  ENTRY_FILE="${INSTALL_DIR}/dist/index.js"
else
  fail "Cannot locate lib/index.mjs or source package.json next to install.sh."
fi
ok "Installed entry point: $ENTRY_FILE"

# 5. Register MCP server
if [[ "$SKIP_MCP" -eq 0 ]]; then
  step "Registering MCP server"
  EXTRA_ARGS=""
  [[ "$ADD_TRUST" -eq 1 ]] && EXTRA_ARGS="--trust"

  "$NODE_BIN" - "$NODE_BIN" "$ENTRY_FILE" "$CURSOR_BIN" "$WORKSPACE_ROOTS" "$STATE_DIR" "$MAX_CONCURRENCY" "$TIMEOUT_SEC" "$EXTRA_ARGS" <<'NODE_EOF'
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');

const [
  , ,
  nodeBin,
  entryFile,
  cursorBin,
  workspaceRoots,
  stateDir,
  maxConcurrency,
  timeoutSec,
  extraArgs,
] = process.argv;

const home = os.homedir();
const targets = [
  { path: path.join(home, '.workbuddy', 'mcp.json'), createIfMissing: true },
  { path: path.join(home, '.codebuddy', '.mcp.json'), createIfMissing: fs.existsSync(path.join(home, '.codebuddy')) },
  { path: path.join(home, '.cursor', 'mcp.json'), createIfMissing: fs.existsSync(path.join(home, '.cursor')) },
];

const envObj = {
  CURSOR_BIN: cursorBin,
  CURSOR_BRIDGE_WORKSPACE_ROOTS: workspaceRoots,
  CURSOR_BRIDGE_STATE_DIR: stateDir,
  CURSOR_BRIDGE_MAX_CONCURRENCY: String(maxConcurrency),
  CURSOR_BRIDGE_DEFAULT_TIMEOUT_SEC: String(timeoutSec),
};
if (extraArgs) {
  envObj.CURSOR_BRIDGE_EXTRA_ARGS = extraArgs;
}

const serverEntry = {
  type: 'stdio',
  command: nodeBin,
  args: [entryFile],
  env: envObj,
};

for (const t of targets) {
  if (!t.createIfMissing && !fs.existsSync(t.path)) continue;
  fs.mkdirSync(path.dirname(t.path), { recursive: true });

  let data = {};
  if (fs.existsSync(t.path)) {
    const raw = fs.readFileSync(t.path, 'utf8');
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    fs.writeFileSync(`${t.path}.bak.${stamp}`, raw, 'utf8');
    try {
      data = raw.trim() ? JSON.parse(raw) : {};
    } catch (err) {
      console.error(`    [fail] Invalid JSON in ${t.path}: ${err.message}`);
      process.exit(1);
    }
  }

  if (!data.mcpServers || typeof data.mcpServers !== 'object') {
    data.mcpServers = {};
  }
  data.mcpServers['wb-cursor-bridge'] = serverEntry;
  fs.writeFileSync(t.path, JSON.stringify(data, null, 2) + '\n', 'utf8');
  console.log(`    [ok] Registered in ${t.path}`);
}
NODE_EOF
fi

# 6. Self-check
if [[ "$NO_SELF_CHECK" -eq 0 ]]; then
  step "Running self-check"
  CURSOR_BIN="$CURSOR_BIN" \
  CURSOR_BRIDGE_WORKSPACE_ROOTS="$WORKSPACE_ROOTS" \
  CURSOR_BRIDGE_STATE_DIR="$STATE_DIR" \
  CURSOR_BRIDGE_SELFCHECK=1 \
  "$NODE_BIN" "$ENTRY_FILE"
  ok "Self-check passed"
fi

echo ""
echo "Installation complete."
echo "Next: open WorkBuddy -> MCP settings -> Trust and enable 'wb-cursor-bridge'."
