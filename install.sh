#!/usr/bin/env bash
#
# AI Config Installer
#
# Installs shell aliases so you can run ai-config from anywhere.
#
# Usage:
#   ./install.sh
#
# After installation:
#   ai-config --project=/path/to/project
#

set -e

# Colors
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Script directory (where ai-config is installed)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${BLUE}  AI Config Installer${NC}"
echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo ""

# Detect shell
SHELL_NAME=$(basename "$SHELL")
case "$SHELL_NAME" in
  zsh)
    SHELL_RC="$HOME/.zshrc"
    ;;
  bash)
    if [[ -f "$HOME/.bash_profile" ]]; then
      SHELL_RC="$HOME/.bash_profile"
    else
      SHELL_RC="$HOME/.bashrc"
    fi
    ;;
  fish)
    SHELL_RC="$HOME/.config/fish/config.fish"
    ;;
  *)
    SHELL_RC="$HOME/.bashrc"
    echo -e "${YELLOW}Unknown shell: $SHELL_NAME. Defaulting to ~/.bashrc${NC}"
    ;;
esac

echo -e "${CYAN}Detected shell:${NC} $SHELL_NAME"
echo -e "${CYAN}Config file:${NC} $SHELL_RC"

# Resolve symlinks so sed -i can edit the real file (BSD sed won't edit symlinks)
while [[ -L "$SHELL_RC" ]]; do
  link_target="$(readlink "$SHELL_RC")"
  if [[ "$link_target" = /* ]]; then
    SHELL_RC="$link_target"
  else
    SHELL_RC="$(cd "$(dirname "$SHELL_RC")" && cd "$(dirname "$link_target")" && pwd)/$(basename "$link_target")"
  fi
done
echo -e "${CYAN}Resolved to:${NC} $SHELL_RC"
echo ""

# Make scripts executable
echo -e "${CYAN}Making scripts executable...${NC}"
chmod +x "$SCRIPT_DIR/setup-project.sh"
chmod +x "$SCRIPT_DIR/serve-docs.sh"
chmod +x "$SCRIPT_DIR/ai-config-fleet.sh"
[[ -f "$SCRIPT_DIR/install-vscode-extensions.sh" ]] && chmod +x "$SCRIPT_DIR/install-vscode-extensions.sh"
echo -e "  ${GREEN}✓${NC} Scripts are executable"
echo ""

# Aliases from an earlier install: nothing to do when they already point here; ask before
# repointing another copy's, and leave them alone when there's no terminal to ask on.
ADD_ALIASES=true
if grep -qF "AI_CONFIG_REPO=\"$SCRIPT_DIR\"" "$SHELL_RC" 2>/dev/null \
  || grep -qF "AI_CONFIG_REPO \"$SCRIPT_DIR\"" "$SHELL_RC" 2>/dev/null; then
  ADD_ALIASES=false
  echo -e "  ${GREEN}✓${NC} The ai-config commands are already in $SHELL_RC"
  echo ""
elif grep -qE "alias ai-config[= ]" "$SHELL_RC" 2>/dev/null; then
  echo -e "${YELLOW}$SHELL_RC already has ai-config commands from another copy${NC}"
  echo ""
  REPLY=n
  if [[ -t 0 ]]; then
    read -p "Point them to this copy? (y/n) " -n 1 -r || REPLY=n
    echo
  fi
  if [[ $REPLY =~ ^[Yy]$ ]]; then
    # Remove old aliases
    if [[ "$OSTYPE" == "darwin"* ]]; then
      sed -i '' '/# AI Config/d' "$SHELL_RC"
      sed -i '' '/alias ai-config=/d' "$SHELL_RC"
      sed -i '' '/alias ai-config-docs=/d' "$SHELL_RC"
      sed -i '' '/alias ai-config-fleet=/d' "$SHELL_RC"
      sed -i '' '/export AI_CONFIG_REPO=/d' "$SHELL_RC"
    else
      sed -i '/# AI Config/d' "$SHELL_RC"
      sed -i '/alias ai-config=/d' "$SHELL_RC"
      sed -i '/alias ai-config-docs=/d' "$SHELL_RC"
      sed -i '/alias ai-config-fleet=/d' "$SHELL_RC"
      sed -i '/export AI_CONFIG_REPO=/d' "$SHELL_RC"
    fi
    echo -e "  ${GREEN}✓${NC} Removed old aliases"
  else
    ADD_ALIASES=false
    echo -e "${YELLOW}The existing commands are left as they are${NC}"
    echo ""
    echo -e "${CYAN}You can manually add these to your shell config:${NC}"
    echo ""
    echo "  # AI Config"
    echo "  export AI_CONFIG_REPO=\"$SCRIPT_DIR\""
    echo "  alias ai-config=\"\$AI_CONFIG_REPO/setup-project.sh\""
    echo "  alias ai-config-docs=\"\$AI_CONFIG_REPO/serve-docs.sh\""
    echo "  alias ai-config-fleet=\"\$AI_CONFIG_REPO/ai-config-fleet.sh\""
    echo ""
  fi
fi

# Add aliases
if [[ "$ADD_ALIASES" == true ]]; then
echo -e "${CYAN}Adding aliases to $SHELL_RC...${NC}"

if [[ "$SHELL_NAME" == "fish" ]]; then
  # Fish shell syntax
  cat >> "$SHELL_RC" << EOF

# AI Config - Universal AI Coding Assistant Configuration
set -gx AI_CONFIG_REPO "$SCRIPT_DIR"
alias ai-config "\$AI_CONFIG_REPO/setup-project.sh"
alias ai-config-docs "\$AI_CONFIG_REPO/serve-docs.sh"
alias ai-config-fleet "\$AI_CONFIG_REPO/ai-config-fleet.sh"
EOF
else
  # Bash/Zsh syntax
  cat >> "$SHELL_RC" << EOF

# AI Config - Universal AI Coding Assistant Configuration
export AI_CONFIG_REPO="$SCRIPT_DIR"
alias ai-config="\$AI_CONFIG_REPO/setup-project.sh"
alias ai-config-docs="\$AI_CONFIG_REPO/serve-docs.sh"
alias ai-config-fleet="\$AI_CONFIG_REPO/ai-config-fleet.sh"
EOF
fi

echo -e "  ${GREEN}✓${NC} Aliases added"
echo ""
fi

# Install global Claude config if directories exist
if [[ -d "$SCRIPT_DIR/stacks" ]] || [[ -d "$SCRIPT_DIR/global-skills" ]] || [[ -f "$SCRIPT_DIR/global/CLAUDE.md" ]]; then
  echo -e "${CYAN}Installing global Claude configuration...${NC}"
  CLAUDE_DIR="$HOME/.claude"
  mkdir -p "$CLAUDE_DIR"

  # Install stacks
  if [[ -d "$SCRIPT_DIR/stacks" ]]; then
    mkdir -p "$CLAUDE_DIR/stacks"
    STACK_COUNT=0
    for file in "$SCRIPT_DIR/stacks"/*.md; do
      if [[ -f "$file" ]]; then
        cp "$file" "$CLAUDE_DIR/stacks/"
        STACK_COUNT=$((STACK_COUNT + 1))
      fi
    done
    [[ $STACK_COUNT -gt 0 ]] && echo -e "  ${GREEN}✓${NC} Installed $STACK_COUNT stack knowledge files"
  fi

  # Link global skills (global-skills/<name>/) into ~/.claude/skills/. Symlinks, so a git pull
  # updates them. An existing skill that isn't our link is left alone.
  # setup-project.sh runs the same step, so a skill added later is linked on the next ai-config run.
  if [[ -d "$SCRIPT_DIR/global-skills" ]]; then
    # shellcheck source=scripts/link-global-skills.sh
    source "$SCRIPT_DIR/scripts/link-global-skills.sh"
    link_global_skills "$SCRIPT_DIR" "$CLAUDE_DIR" false true
  fi

  # Guard every Claude Code session, not only ai-config projects (backs up settings.json first)
  if [[ -x "$SCRIPT_DIR/scripts/install-global-guard.sh" ]] && command -v jq >/dev/null 2>&1; then
    "$SCRIPT_DIR/scripts/install-global-guard.sh" || echo -e "  ${YELLOW}○${NC} Global safety guard not installed (see the message above)"
  fi

  # Install global CLAUDE.md (only if it doesn't exist)
  if [[ -f "$SCRIPT_DIR/global/CLAUDE.md" ]] && [[ ! -f "$CLAUDE_DIR/CLAUDE.md" ]]; then
    cp "$SCRIPT_DIR/global/CLAUDE.md" "$CLAUDE_DIR/CLAUDE.md"
    echo -e "  ${GREEN}✓${NC} Installed global CLAUDE.md"
  fi
  echo ""
fi

# ai-config and the safety guard both need jq; say so now instead of on the first project.
if ! command -v jq >/dev/null 2>&1; then
  case "$(uname -s)" in
    Darwin) JQ_CMD="brew install jq" ;;
    *) JQ_CMD="sudo apt-get install jq   (or your system's package manager)" ;;
  esac
  echo -e "${YELLOW}One tool is missing: jq${NC}"
  echo "  ai-config can't set up a project without it, and the safety guard for all your"
  echo "  Claude sessions isn't on yet. Install it, then run this installer again:"
  echo ""
  echo "    $JQ_CMD"
  echo ""
fi

# Summary
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${GREEN}  Installation Complete!${NC}"
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo ""
echo -e "${CYAN}To start using ai-config, run:${NC}"
echo ""
echo -e "  ${YELLOW}source $SHELL_RC${NC}"
echo ""
echo -e "Or open a new terminal window."
echo ""
echo -e "${CYAN}Then configure any project:${NC}"
echo ""
echo -e "  ${YELLOW}ai-config --project=/path/to/project${NC}"
echo ""
echo -e "${CYAN}Quick examples:${NC}"
echo "  ai-config --project=.                     # Current directory"
echo "  ai-config --refresh --project=.           # Update existing"
echo "  ai-config --dry-run --project=.           # Preview changes"
echo "  ai-config-fleet --root=~/sites            # Health-check every project"
echo ""
echo -e "${CYAN}Documentation:${NC}"
echo "  https://roberthallatt999.github.io/claude-optimizer/"
echo ""
