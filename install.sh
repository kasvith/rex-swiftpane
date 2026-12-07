#!/bin/sh
# Installs swiftpane on macOS: the command, the agent skill, and the Rex action.
#
#   curl -fsSL https://raw.githubusercontent.com/kasvith/rex-swiftpane/main/install.sh | sh
#
# SWIFTPANE_VERSION=0.1.0   install that release instead of the latest
# SWIFTPANE_BIN_DIR=dir     where the command goes (default ~/.local/bin)
# SWIFTPANE_ARCHIVE=file    install from a local archive (make install uses this)
set -eu

repo=kasvith/rex-swiftpane
bin_dir=${SWIFTPANE_BIN_DIR:-$HOME/.local/bin}
[ "$(uname -s)" = Darwin ] || { echo "swiftpane runs on macOS only." >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
if [ -n "${SWIFTPANE_ARCHIVE:-}" ]; then
  cp "$SWIFTPANE_ARCHIVE" "$tmp/swiftpane.tar.gz"
else
  if [ -n "${SWIFTPANE_VERSION:-}" ]; then
    url="https://github.com/$repo/releases/download/v$SWIFTPANE_VERSION/swiftpane-macos.tar.gz"
  else
    url="https://github.com/$repo/releases/latest/download/swiftpane-macos.tar.gz"
  fi
  echo "Downloading $url"
  curl -fsSL "$url" -o "$tmp/swiftpane.tar.gz"
fi
tar -xzf "$tmp/swiftpane.tar.gz" -C "$tmp"
src="$tmp/swiftpane"

# The command.
mkdir -p "$bin_dir"
install -m 755 "$src/swiftpane" "$bin_dir/swiftpane"
echo "Installed $("$bin_dir/swiftpane" --version) in $bin_dir"
case ":$PATH:" in
  *":$bin_dir:"*) ;;
  *) echo "  $bin_dir isn't on your PATH. Add it to your shell's profile: export PATH=\"$bin_dir:\$PATH\"" ;;
esac

# The agent skill (agentskills.io). ~/.agents/skills is read by Codex, Gemini CLI and OpenCode;
# Claude Code and GitHub Copilot read their own folders, so it goes there too when they're installed.
for dir in "$HOME/.agents" "$HOME/.claude" "$HOME/.copilot"; do
  [ "$dir" = "$HOME/.agents" ] || [ -d "$dir" ] || continue
  skill="$dir/skills/swiftpane"
  if [ -e "$skill" ] && [ ! -f "$skill/SKILL.md" ]; then
    echo "  Skipped $skill: it exists and isn't the swiftpane skill."
    continue
  fi
  rm -rf "$skill"
  mkdir -p "$dir/skills"
  cp -R "$src/skills/swiftpane" "$skill"
  echo "Installed the agent skill in $skill"
done

# The Rex action: ctrl+cmd+p opens a preview beside the focused pane.
rex_dir="${XDG_CONFIG_HOME:-$HOME/.config}/rex"
if [ -d "$rex_dir" ]; then
  sed "s|^local installed = .*|local installed = \"$bin_dir/swiftpane\"|" "$src/rex/swiftpane.lua" > "$rex_dir/swiftpane.lua"
  if ! grep -q "swiftpane.lua" "$rex_dir/init.lua" 2>/dev/null; then
    printf '\n-- swiftpane: ctrl+cmd+p opens a SwiftUI preview beside the focused pane.\ndofile("%s")\n' \
      "$rex_dir/swiftpane.lua" >> "$rex_dir/init.lua"
  fi
  command -v rex >/dev/null 2>&1 && rex config reload >/dev/null 2>&1 || true
  echo "Installed the Rex action in $rex_dir/swiftpane.lua (ctrl+cmd+p)"
fi

command -v swiftc >/dev/null 2>&1 || echo "  Live previews need the Swift toolchain: xcode-select --install"
