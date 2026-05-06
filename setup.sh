#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${BLUE}▸${NC} $*"; }
success() { echo -e "${GREEN}✓${NC} $*"; }
warn()    { echo -e "${YELLOW}⚠${NC}  $*"; }
die()     { echo -e "\n${RED}✗ Error:${NC} $*\n" >&2; exit 1; }
ask()     { echo -e "${YELLOW}?${NC}  $*"; }

NTFY_PORT=8090
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="$HOME/.claude-remote-approver.json"

echo ""
echo -e "${BOLD}claude-phone-approver setup${NC}"
echo -e "Approve Claude Code prompts from your iPhone\n"

# ── 1. Docker installed? ─────────────────────────────────────────────────────
info "Checking Docker..."
if ! command -v docker &>/dev/null; then
  die "Docker not found.\n  Install Docker Desktop: https://docs.docker.com/desktop/install/mac-install/\n  Then re-run this script."
fi

# ── 2. Docker running? ───────────────────────────────────────────────────────
if ! docker info &>/dev/null 2>&1; then
  warn "Docker is not running. Attempting to start Docker Desktop..."
  open -a Docker 2>/dev/null || die "Could not launch Docker Desktop. Please start it manually and re-run."
  echo -n "   Waiting for Docker to start"
  for i in $(seq 1 30); do
    sleep 2
    if docker info &>/dev/null 2>&1; then
      echo; success "Docker is running"; break
    fi
    echo -n "."
    if [ "$i" -eq 30 ]; then
      echo
      die "Docker did not start after 60s. Open Docker Desktop manually and re-run."
    fi
  done
else
  success "Docker is running"
fi

# ── 3. docker compose v2? ────────────────────────────────────────────────────
if ! docker compose version &>/dev/null 2>&1; then
  die "docker compose (v2) not found. Update Docker Desktop to version 3.3.0+."
fi

# ── 4. Port available? ───────────────────────────────────────────────────────
info "Checking port $NTFY_PORT..."
if lsof -iTCP:"$NTFY_PORT" -sTCP:LISTEN &>/dev/null 2>&1; then
  PROC_PID=$(lsof -iTCP:"$NTFY_PORT" -sTCP:LISTEN -t 2>/dev/null | head -1 || echo "")
  PROC_NAME=$(ps -p "$PROC_PID" -o comm= 2>/dev/null || echo "unknown")

  # If it's already our ntfy container, that's fine
  if docker compose -f "$SCRIPT_DIR/docker-compose.yml" ps --services --filter "status=running" 2>/dev/null | grep -q ntfy; then
    success "Port $NTFY_PORT in use by our ntfy container — already running"
  else
    warn "Port $NTFY_PORT is already in use by: $PROC_NAME (PID ${PROC_PID:-?})"
    echo ""
    ask "Enter an alternative port [default: 8091]: "
    read -r ALT_PORT </dev/tty
    NTFY_PORT="${ALT_PORT:-8091}"
    if lsof -iTCP:"$NTFY_PORT" -sTCP:LISTEN &>/dev/null 2>&1; then
      die "Port $NTFY_PORT is also in use. Free up a port and re-run."
    fi
    # Patch docker-compose.yml for the new port
    sed -i '' "s/[0-9]*:80/$NTFY_PORT:80/" "$SCRIPT_DIR/docker-compose.yml"
    success "Using port $NTFY_PORT"
  fi
else
  success "Port $NTFY_PORT is free"
fi

# ── 5. Node.js ≥18 ──────────────────────────────────────────────────────────
info "Checking Node.js..."
if ! command -v node &>/dev/null; then
  if command -v brew &>/dev/null; then
    warn "Node.js not found. Installing via Homebrew..."
    brew install node || die "Homebrew install failed. Try manually: https://nodejs.org"
  else
    die "Node.js not found.\n  Install via Homebrew: brew install node\n  Or download: https://nodejs.org"
  fi
fi

NODE_MAJOR=$(node --version | sed 's/v//' | cut -d. -f1)
if [ "$NODE_MAJOR" -lt 18 ]; then
  if command -v brew &>/dev/null; then
    warn "Node.js v$NODE_MAJOR found, need ≥18. Upgrading via Homebrew..."
    brew upgrade node || brew install node@20 || die "Failed to upgrade Node.js. Install manually: https://nodejs.org"
  else
    die "Node.js ≥18 required (found v$NODE_MAJOR).\n  Upgrade from: https://nodejs.org"
  fi
fi
success "Node.js $(node --version)"

# ── 6. npm writable? (permissions check) ────────────────────────────────────
info "Checking npm permissions..."
if ! command -v npm &>/dev/null; then
  die "npm not found. Reinstall Node.js from https://nodejs.org"
fi

NPM_PREFIX=$(npm config get prefix 2>/dev/null)
if [ ! -w "$NPM_PREFIX" ] && [ ! -w "$NPM_PREFIX/bin" ]; then
  warn "npm global prefix ($NPM_PREFIX) is not writable."
  warn "This may require sudo. To fix without sudo, run:"
  warn "  mkdir -p \"\$HOME/.npm-global\""
  warn "  npm config set prefix \"\$HOME/.npm-global\""
  warn "  echo 'export PATH=\"\$HOME/.npm-global/bin:\$PATH\"' >> ~/.zshrc && source ~/.zshrc"
  ask "Try with sudo? [y/N]: "
  read -r USE_SUDO </dev/tty
  if [[ "$USE_SUDO" =~ ^[Yy]$ ]]; then
    NPM_INSTALL_CMD="sudo npm install -g"
  else
    die "Fix npm permissions and re-run."
  fi
else
  NPM_INSTALL_CMD="npm install -g"
fi

# ── 7. ~/.claude writable? ───────────────────────────────────────────────────
info "Checking Claude Code config..."
CLAUDE_DIR="$HOME/.claude"
if [ ! -d "$CLAUDE_DIR" ]; then
  mkdir -p "$CLAUDE_DIR" || die "Cannot create $CLAUDE_DIR — check your home directory permissions."
fi
if [ ! -w "$CLAUDE_DIR" ]; then
  die "$CLAUDE_DIR is not writable.\n  Fix with: chmod u+w \"$CLAUDE_DIR\""
fi
success "~/.claude is writable"

# ── 8. Generate ntfy config ──────────────────────────────────────────────────
info "Generating ntfy server config..."
MAC_HOSTNAME="$(scutil --get LocalHostName).local"
mkdir -p "$SCRIPT_DIR/ntfy"
cat > "$SCRIPT_DIR/ntfy/server.yml" << YMLAEOF
base-url: "http://${MAC_HOSTNAME}:${NTFY_PORT}"
upstream-base-url: "https://ntfy.sh"
YMLAEOF
success "ntfy config generated for $MAC_HOSTNAME"

# ── 9. Start ntfy ────────────────────────────────────────────────────────────
info "Starting ntfy container..."
cd "$SCRIPT_DIR"
docker compose up -d

echo -n "   Waiting for ntfy"
for i in $(seq 1 20); do
  sleep 2
  if curl -sf "http://localhost:$NTFY_PORT/v1/health" &>/dev/null; then
    echo; success "ntfy running at http://localhost:$NTFY_PORT"; break
  fi
  echo -n "."
  if [ "$i" -eq 20 ]; then
    echo
    die "ntfy failed to start after 40s.\n  Debug with: docker compose -f \"$SCRIPT_DIR/docker-compose.yml\" logs"
  fi
done

# ── 10. Install claude-remote-approver ───────────────────────────────────────
info "Installing claude-remote-approver..."
if npm list -g claude-remote-approver --depth=0 &>/dev/null 2>&1; then
  success "claude-remote-approver already installed"
else
  $NPM_INSTALL_CMD claude-remote-approver \
    || die "npm install failed.\n  Try: sudo npm install -g claude-remote-approver"
  success "claude-remote-approver installed"
fi

# ── 11. Write config (skip if already pointing to our ntfy) ─────────────────
info "Configuring claude-remote-approver..."
SKIP_CONFIG=0

if [ -f "$CONFIG_FILE" ]; then
  EXISTING_SERVER=$(python3 -c "import json; d=json.load(open('$CONFIG_FILE')); print(d.get('ntfyServer',''))" 2>/dev/null || echo "")
  if [ "$EXISTING_SERVER" = "http://localhost:$NTFY_PORT" ]; then
    success "Config already points to self-hosted ntfy — keeping it"
    SKIP_CONFIG=1
  else
    warn "Existing config found pointing to: ${EXISTING_SERVER:-unknown}"
    ask "Overwrite with self-hosted ntfy config? [Y/n]: "
    read -r OVERWRITE </dev/tty
    if [[ "$OVERWRITE" =~ ^[Nn]$ ]]; then
      SKIP_CONFIG=1
      warn "Keeping existing config. ntfy may not be used."
    fi
  fi
fi

if [ "$SKIP_CONFIG" -eq 0 ]; then
  TOPIC="cra-$(openssl rand -hex 16)"
  MAC_HOSTNAME="$(scutil --get LocalHostName).local"
  cat > "$CONFIG_FILE" << JSONEOF
{
  "topic": "$TOPIC",
  "ntfyServer": "http://${MAC_HOSTNAME}:$NTFY_PORT",
  "timeout": 120,
  "planTimeout": 300,
  "autoApprove": [],
  "autoDeny": [],
  "ntfyUsername": "",
  "ntfyPassword": ""
}
JSONEOF
  chmod 600 "$CONFIG_FILE"
  success "Config written (topic: $TOPIC)"
fi

# ── 12. Install Claude Code hook ─────────────────────────────────────────────
info "Installing Claude Code hook..."
if ! command -v claude-remote-approver &>/dev/null; then
  die "claude-remote-approver command not found after install.\n  Check your PATH includes npm's global bin directory."
fi

claude-remote-approver enable \
  || die "Failed to install hook.\n  Make sure Claude Code is installed: https://claude.ai/code"
success "Hook installed in ~/.claude/settings.json"

# ── 13. Done — print subscription info ───────────────────────────────────────
TOPIC=$(python3 -c "import json; print(json.load(open('$CONFIG_FILE'))['topic'])" 2>/dev/null || echo "")
LOCAL_IP=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo "YOUR_MAC_LOCAL_IP")
TAILSCALE_IP=$(tailscale ip -4 2>/dev/null || echo "")

echo ""
echo -e "${BOLD}══════════════════════════════════════════════${NC}"
echo -e "${GREEN}${BOLD}  Setup complete!${NC}"
echo -e "${BOLD}══════════════════════════════════════════════${NC}"
echo ""
echo -e "  ${BOLD}Step 1:${NC} Install the ${BLUE}ntfy${NC} app on your iPhone"
echo "          App Store → search 'ntfy'"
echo ""
echo -e "  ${BOLD}Step 2:${NC} Open ntfy → tap + → Subscribe to topic:"
echo ""
echo -e "          ${BOLD}Server:${NC}  http://$LOCAL_IP:$NTFY_PORT"
echo -e "          ${BOLD}Topic:${NC}   $TOPIC"
echo ""
if [ -n "$TAILSCALE_IP" ]; then
  echo -e "          ${BOLD}Via Tailscale (works on cellular too):${NC}"
  echo -e "          Server: http://$TAILSCALE_IP:$NTFY_PORT"
  echo -e "          Topic:  $TOPIC"
  echo ""
else
  echo -e "  ${YELLOW}Tip:${NC} For cellular access, install Tailscale on Mac + iPhone"
  echo "       then re-run this script to get a Tailscale subscription URL."
  echo ""
fi
echo -e "  ${BOLD}Step 3:${NC} Test it:"
echo "          claude-remote-approver test"
echo ""
echo -e "  ${BOLD}Manage:${NC}"
echo "          claude-remote-approver status   — show config"
echo "          claude-remote-approver disable  — pause (keeps config)"
echo "          bash uninstall.sh               — full teardown"
echo ""
