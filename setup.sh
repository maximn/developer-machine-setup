#!/usr/bin/env bash
# Sets up a new Mac from this repo. Safe to re-run: each step checks before it changes anything.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

step() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
note() { printf '    %s\n' "$*"; }

# Writes through symlinks, so dotfiles managed elsewhere stay linked.
prepend_to_file() {  # prepend_to_file <file> <text>
  local file="$1" text="$2" tmp
  tmp="$(mktemp)"
  { printf '%s\n' "$text"; cat "$file"; } > "$tmp"
  cat "$tmp" > "$file"
  rm -f "$tmp"
}

# After the repo moves, lines written by earlier runs point at files that are gone. The first
# is rewritten where it stands, which keeps its load order; the rest are duplicates and go.
# Only plain absolute paths count as ours: one with $, ~ or quotes is the user's own line,
# and only its shell or app can tell whether the file exists.
repoint_moved_lines() {  # repoint_moved_lines <file> <section or ""> <prefix> <path>; prints the old paths
  local file="$1" section="$2" prefix="$3" path="$4" line target moved="" tmp
  local current="$prefix\"$path\"" has_current="" in_section=""
  [[ -z "$section" ]] && in_section=1
  grep -qxF "$current" "$file" && has_current=1
  tmp="$(mktemp)" || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ -n "$section" && "$line" == "["* ]]; then
      if [[ "$line" == "$section" ]]; then in_section=1; else in_section=""; fi
    fi
    if [[ -n "$in_section" && "$line" == "$prefix\""*"/dotfiles/${path##*/}\"" ]]; then
      target="${line#"$prefix\""}"
      target="${target%\"}"
      if [[ "$target" == /* && "$target" != *[\$~\"\'\`\\]* && ! -e "$target" ]]; then
        moved="${moved:+$moved, }$target"
        [[ -n "$has_current" ]] && continue
        line="$current"
        has_current=1
      fi
    fi
    printf '%s\n' "$line"
  done < "$file" > "$tmp" || { rm -f "$tmp"; return 1; }
  if [[ -n "$moved" ]]; then
    cat "$tmp" > "$file" || { rm -f "$tmp"; return 1; }
  fi
  rm -f "$tmp"
  printf '%s' "$moved"
}

find_brew() {
  command -v brew 2>/dev/null && return
  local candidate
  for candidate in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    [[ -x "$candidate" ]] && { echo "$candidate"; return; }
  done
  return 1
}

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "This script is for macOS." >&2
  exit 1
fi

step "Xcode Command Line Tools"
if xcode-select -p >/dev/null 2>&1; then
  note "already installed"
else
  xcode-select --install
  echo "Finish the Command Line Tools install in the dialog that opened, then re-run ./setup.sh"
  exit 1
fi

step "Homebrew"
if BREW="$(find_brew)"; then
  note "already installed"
else
  /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  BREW="$(find_brew)"
fi
eval "$("$BREW" shellenv)"
touch "$HOME/.zprofile"
if ! grep -q 'brew shellenv' "$HOME/.zprofile"; then
  # shellcheck disable=SC2016  # $(...) is meant to be written literally
  printf '\neval "$(%s shellenv)"\n' "$BREW" >> "$HOME/.zprofile"
  note "added Homebrew to ~/.zprofile"
fi

step "Apps and tools from the Brewfile"
# A failed install doesn't stop the setup: the steps below don't need it.
# The failures are listed at the end.
BUNDLE_FAILED=""
brew bundle --file="$REPO_DIR/Brewfile" || BUNDLE_FAILED=1
# Your own additions, kept out of git so `git pull` never conflicts with them.
BREWFILE_LOCAL="$REPO_DIR/Brewfile.local"
if [[ -f "$BREWFILE_LOCAL" ]]; then
  step "Apps and tools from Brewfile.local"
  brew bundle --file="$BREWFILE_LOCAL" || BUNDLE_FAILED=1
fi

step "Shell config"
ZSHRC_LINE="source \"$REPO_DIR/dotfiles/zshrc\""
touch "$HOME/.zshrc"
MOVED_FROM="$(repoint_moved_lines "$HOME/.zshrc" "" 'source ' "$REPO_DIR/dotfiles/zshrc")"
if [[ -n "$MOVED_FROM" ]]; then
  note "updated ~/.zshrc to source it from here instead of $MOVED_FROM"
elif grep -qxF "$ZSHRC_LINE" "$HOME/.zshrc"; then
  note "already sourced from ~/.zshrc"
else
  printf '\n%s\n' "$ZSHRC_LINE" >> "$HOME/.zshrc"
  note "added to the end of ~/.zshrc"
fi

step "Ghostty config"
GHOSTTY_CONFIG="${XDG_CONFIG_HOME:-$HOME/.config}/ghostty/config"
GHOSTTY_LINE="config-file = \"$REPO_DIR/dotfiles/ghostty\""
mkdir -p "$(dirname "$GHOSTTY_CONFIG")"
touch "$GHOSTTY_CONFIG"
MOVED_FROM="$(repoint_moved_lines "$GHOSTTY_CONFIG" "" 'config-file = ' "$REPO_DIR/dotfiles/ghostty")"
if [[ -n "$MOVED_FROM" ]]; then
  note "updated $GHOSTTY_CONFIG to load it from here instead of $MOVED_FROM"
elif grep -qxF "$GHOSTTY_LINE" "$GHOSTTY_CONFIG"; then
  note "already loaded from $GHOSTTY_CONFIG"
else
  printf '\n%s\n' "$GHOSTTY_LINE" >> "$GHOSTTY_CONFIG"
  note "added to the end of $GHOSTTY_CONFIG (applies to new Ghostty windows)"
fi
# Listed after the repo's file, so it loads later and its settings win. The ? makes it
# optional, and the path is relative to $GHOSTTY_CONFIG.
GHOSTTY_LOCAL_LINE="config-file = ?config.local"
if ! grep -qxF "$GHOSTTY_LOCAL_LINE" "$GHOSTTY_CONFIG"; then
  printf '%s\n' "$GHOSTTY_LOCAL_LINE" >> "$GHOSTTY_CONFIG"
  note "settings in $(dirname "$GHOSTTY_CONFIG")/config.local now override the repo's"
fi

step "herdr config"
# herdr's config.toml has no include directive, so it is copied rather than linked.
HERDR_CONFIG="$HOME/.config/herdr/config.toml"
if [[ ! -f "$HERDR_CONFIG" ]]; then
  mkdir -p "$(dirname "$HERDR_CONFIG")"
  cp "$REPO_DIR/dotfiles/herdr.toml" "$HERDR_CONFIG"
  note "created $HERDR_CONFIG"
elif grep -q '^switch_tab' "$HERDR_CONFIG"; then
  note "tab shortcut already set in $HERDR_CONFIG"
elif ! grep -q '^\[keys\]' "$HERDR_CONFIG"; then
  printf '\n[keys]\nswitch_tab = "alt+1..9"\n' >> "$HERDR_CONFIG"
  note "added Option+1..9 tab switching to $HERDR_CONFIG"
else
  note "add switch_tab = \"alt+1..9\" under [keys] in $HERDR_CONFIG"
fi

step "Git config"
GIT_INCLUDE="$REPO_DIR/dotfiles/gitconfig"
touch "$HOME/.gitconfig"
MOVED_FROM="$(repoint_moved_lines "$HOME/.gitconfig" '[include]' $'\tpath = ' "$GIT_INCLUDE")"
if [[ -n "$MOVED_FROM" ]]; then
  note "updated ~/.gitconfig to include it from here instead of $MOVED_FROM"
elif git config --global --get-all include.path 2>/dev/null | grep -qxF "$GIT_INCLUDE"; then
  note "already included from ~/.gitconfig"
else
  # At the top, so anything already in ~/.gitconfig takes precedence.
  prepend_to_file "$HOME/.gitconfig" "$(printf '[include]\n\tpath = "%s"\n' "$GIT_INCLUDE")"
  note "included at the top of ~/.gitconfig"
fi

SSH_KEY="$HOME/.ssh/id_ed25519.pub"
if [[ -n "$(git config --global user.signingkey || true)" ]]; then
  note "commit signing already configured"
elif [[ -f "$SSH_KEY" ]]; then
  git config --global gpg.format ssh
  git config --global user.signingkey "$SSH_KEY"
  git config --global commit.gpgsign true
  note "commits will be signed with $SSH_KEY"
  note "add it to GitHub as a signing key: gh ssh-key add $SSH_KEY --type signing"
else
  note "no SSH key yet, so commit signing is off. Create one, then re-run ./setup.sh:"
  note "  ssh-keygen -t ed25519 -C \"you@example.com\""
fi

# Without an allowed signers file, git log --show-signature shows an error instead of "Good signature".
SIGNING_KEY="$(git config --global user.signingkey || true)"
[[ -f "${SIGNING_KEY/#\~/$HOME}" ]] && SIGNING_KEY="$(cat "${SIGNING_KEY/#\~/$HOME}")"
read -r KEY_TYPE KEY_DATA _ <<< "${SIGNING_KEY#key::}" || true
ALLOWED_SIGNERS="$(git config --global gpg.ssh.allowedSignersFile || true)"
GIT_EMAIL="$(git config --global user.email || true)"
if [[ "$(git config --global gpg.format || true)" != ssh || -z "${KEY_DATA:-}" ]]; then
  :  # not signing with an SSH key
elif [[ -n "$ALLOWED_SIGNERS" ]]; then
  if grep -qF "$KEY_DATA" "${ALLOWED_SIGNERS/#\~/$HOME}" 2>/dev/null; then
    note "signature verification already set up"
  else
    note "to verify your signatures, add your key to $ALLOWED_SIGNERS"
  fi
elif [[ -z "$GIT_EMAIL" ]]; then
  note "set your git email (see the end), then re-run ./setup.sh so git can verify your signatures"
else
  ALLOWED_SIGNERS="$HOME/.ssh/allowed_signers"
  if ! grep -qF "$KEY_DATA" "$ALLOWED_SIGNERS" 2>/dev/null; then
    printf '%s namespaces="git" %s %s\n' "$GIT_EMAIL" "$KEY_TYPE" "$KEY_DATA" >> "$ALLOWED_SIGNERS"
  fi
  git config --global gpg.ssh.allowedSignersFile "$ALLOWED_SIGNERS"
  note "git can verify your signatures now: git log --show-signature"
fi

step "SSH config"
SSH_CONFIG="$HOME/.ssh/config"
if grep -qi '^[[:space:]]*UseKeychain' "$SSH_CONFIG" 2>/dev/null; then
  note "already uses the macOS keychain"
else
  [[ -d "$HOME/.ssh" ]] || mkdir -m 700 "$HOME/.ssh"
  [[ -f "$SSH_CONFIG" ]] || (umask 077 && touch "$SSH_CONFIG")
  { echo; printf '%s\n' \
    '# Added by developer-machine-setup: ask for SSH key passphrases once, then keep them in the keychain' \
    'Host *' \
    '  IgnoreUnknown UseKeychain' \
    '  UseKeychain yes' \
    '  AddKeysToAgent yes'; } >> "$SSH_CONFIG"
  note "added keychain settings to the end of $SSH_CONFIG"
fi

step "Docker CLI plugins (compose, buildx)"
DOCKER_CONFIG_FILE="$HOME/.docker/config.json"
PLUGIN_DIR="$HOMEBREW_PREFIX/lib/docker/cli-plugins"
if ! command -v docker >/dev/null; then
  note "docker CLI not installed, skipping"
elif [[ ! -f "$DOCKER_CONFIG_FILE" ]]; then
  mkdir -p "$HOME/.docker"
  printf '{\n  "cliPluginsExtraDirs": ["%s"]\n}\n' "$PLUGIN_DIR" > "$DOCKER_CONFIG_FILE"
  note "created $DOCKER_CONFIG_FILE"
elif grep -qF "$PLUGIN_DIR" "$DOCKER_CONFIG_FILE"; then
  note "already configured"
elif command -v jq >/dev/null; then
  tmp="$(mktemp)"
  jq --arg dir "$PLUGIN_DIR" '.cliPluginsExtraDirs = ((.cliPluginsExtraDirs // []) + [$dir])' \
    "$DOCKER_CONFIG_FILE" > "$tmp"
  cat "$tmp" > "$DOCKER_CONFIG_FILE"
  rm -f "$tmp"
  note "added $PLUGIN_DIR to $DOCKER_CONFIG_FILE"
else
  note "add \"cliPluginsExtraDirs\": [\"$PLUGIN_DIR\"] to $DOCKER_CONFIG_FILE"
fi

step "Done. Next steps:"
note "- Open a new terminal (Ghostty) to load the shell config"
note "- Log in to GitHub: gh auth login"
note "- Start Docker: colima start (or open OrbStack if you use it instead)"
note "- Optional macOS tweaks: ./macos-defaults.sh"
if [[ -z "$(git config --global user.email || true)" ]]; then
  note "- Set your git identity: git config --global user.name \"Your Name\""
  note "                         git config --global user.email \"you@example.com\""
fi

if [[ -n "$BUNDLE_FAILED" ]]; then
  step "Some Brewfile entries didn't install"
  for brewfile in "$REPO_DIR/Brewfile" "$BREWFILE_LOCAL"; do
    [[ -f "$brewfile" ]] || continue
    brew bundle check --file="$brewfile" --no-upgrade --verbose 2>&1 | sed 's/^/    /' || true
  done
  note "Look for \"Error:\" in the brew bundle output above, fix it, then re-run ./setup.sh"
  exit 1
fi
