#!/usr/bin/env bash
set -euo pipefail

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'
RED='\033[0;31m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${BLUE}▸${NC} $*"; }
success() { echo -e "${GREEN}✓${NC} $*"; }
warn()    { echo -e "${YELLOW}⚠${NC}  $*"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo ""
echo -e "${BOLD}claude-phone-approver uninstall${NC}\n"
echo -e "${YELLOW}This will remove the Claude Code hook and stop the ntfy container.${NC}"
echo -n "Continue? [y/N]: "
read -r CONFIRM </dev/tty
[[ "$CONFIRM" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }
echo ""

info "Removing Claude Code hook..."
if command -v claude-remote-approver &>/dev/null; then
  claude-remote-approver uninstall && success "Hook removed" \
    || warn "Hook removal failed (may already be removed)"
else
  warn "claude-remote-approver not in PATH — skipping hook removal"
fi

info "Stopping ntfy container..."
cd "$SCRIPT_DIR"
if docker compose ps --services --filter "status=running" 2>/dev/null | grep -q ntfy; then
  docker compose down && success "ntfy stopped and removed"
else
  warn "ntfy container not running — skipping"
fi

echo ""
echo -e "${BOLD}Optionally also clean up:${NC}"
echo "  npm uninstall -g claude-remote-approver"
echo "  rm ~/.claude-remote-approver.json"
echo ""
success "Done."
