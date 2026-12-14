#!/usr/bin/env sh
set -eu

REPOSITORY="accloud-proj/x-cmd"
VERSION="latest"
INSTALL_DIR="${HOME}/.local/x-cmd"
GITHUB_MIRROR=""
BUILT_IN_GITHUB_MIRROR="https://github.uzfdafw.cc"

usage() {
  cat <<'EOF'
Install x-cmd from GitHub Releases.

Usage: install.sh [options]
  --version VERSION       Release version (default: latest)
  --github-mirror [URL]   Use the built-in GitHub mirror, or a custom mirror URL
  -h, --help              Show this help
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --version) VERSION="${2:?missing value for --version}"; shift 2 ;;
    --github-mirror)
      if [ "$#" -gt 1 ] && [ "${2#-}" = "$2" ]; then
        GITHUB_MIRROR="$2"
        shift 2
      else
        GITHUB_MIRROR="$BUILT_IN_GITHUB_MIRROR"
        shift
      fi
      ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -n "$GITHUB_MIRROR" ]; then
  case "$GITHUB_MIRROR" in
    http://*|https://*) ;;
    *) GITHUB_MIRROR="https://${GITHUB_MIRROR}" ;;
  esac
  GITHUB_MIRROR="${GITHUB_MIRROR%/}"
fi

case "$(uname -s)" in
  Linux) OS="linux" ;;
  Darwin) OS="darwin" ;;
  FreeBSD) OS="freebsd" ;;
  OpenBSD) OS="openbsd" ;;
  *) echo "Unsupported operating system: $(uname -s)" >&2; exit 1 ;;
esac

case "$(uname -m)" in
  x86_64|amd64) ARCH="amd64" ;;
  arm64|aarch64) ARCH="arm64" ;;
  armv7l|armv7) ARCH="arm" ;;
  riscv64) ARCH="riscv64" ;;
  loongarch64|loong64) ARCH="loong64" ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

ASSET="x-cmd_${OS}_${ARCH}.tar.gz"
CHECKSUM="${ASSET%.tar.gz}_sum.txt"

if [ "$VERSION" = "latest" ]; then
  RELEASE_PATH="latest/download"
else
  case "$VERSION" in v*) ;; *) VERSION="v${VERSION}" ;; esac
  RELEASE_PATH="download/${VERSION}"
fi

github_url() {
  target="https://github.com/${REPOSITORY}/releases/${RELEASE_PATH}/$1"
  if [ -n "$GITHUB_MIRROR" ]; then
  printf '%s/%s' "$GITHUB_MIRROR" "$target"
  else
  printf '%s' "$target"
  fi
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT INT TERM

download() {
  url="$1"
  destination="$2"
  if command -v curl >/dev/null 2>&1; then
    curl --fail --location --retry 3 --output "$destination" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget --tries=3 --output-document="$destination" "$url"
  else
    echo "curl or wget is required" >&2
    exit 1
  fi
}

download_github() {
  file_name="$1"
  destination="$2"
  if [ -n "$GITHUB_MIRROR" ]; then
    download "$(github_url "$file_name")" "$destination"
    return
  fi
  if download "$(github_url "$file_name")" "$destination"; then
    return
  fi
  GITHUB_MIRROR="$BUILT_IN_GITHUB_MIRROR"
  echo "GitHub is unavailable. Switching to the built-in mirror." >&2
  download "$(github_url "$file_name")" "$destination"
}

echo "Downloading ${ASSET}..."
download_github "$ASSET" "$TMP_DIR/$ASSET"
download_github "$CHECKSUM" "$TMP_DIR/$CHECKSUM"

EXPECTED="$(awk -v asset="$ASSET" '$2 == asset || $2 == "*" asset { print $1; exit }' "$TMP_DIR/$CHECKSUM")"
if [ -z "$EXPECTED" ]; then
  echo "No checksum found for ${ASSET}" >&2
  exit 1
fi
if command -v sha256sum >/dev/null 2>&1; then
  ACTUAL="$(sha256sum "$TMP_DIR/$ASSET" | awk '{print $1}')"
else
  ACTUAL="$(shasum -a 256 "$TMP_DIR/$ASSET" | awk '{print $1}')"
fi
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "Checksum verification failed for ${ASSET}" >&2
  exit 1
fi

tar -xzf "$TMP_DIR/$ASSET" -C "$TMP_DIR"
mkdir -p "$INSTALL_DIR"
install -m 0755 "$TMP_DIR/x-cmd" "$INSTALL_DIR/x-cmd"
if [ -n "$GITHUB_MIRROR" ]; then
  "$INSTALL_DIR/x-cmd" config set --github-mirror "$GITHUB_MIRROR"
fi
echo "Installed executable: ${INSTALL_DIR}/x-cmd"

add_path_config() {
  config_file="$1"
  config_line="$2"
  mkdir -p "$(dirname "$config_file")"
  if [ -f "$config_file" ] && grep -Fqx '# x-cmd PATH' "$config_file"; then
    return
  fi
  printf '\n# x-cmd PATH\n%s\n' "$config_line" >> "$config_file"
  echo "Updated PATH configuration: ${config_file}"
}

parent_shell="$(ps -p "${PPID:-0}" -o comm= 2>/dev/null | awk '{print $1}' || :)"
parent_shell="${parent_shell##*/}"
parent_shell="${parent_shell#-}"
case "$parent_shell" in
  bash|zsh|fish|sh) current_shell="$parent_shell" ;;
  *) current_shell="${SHELL:-}"; current_shell="${current_shell##*/}" ;;
esac
path_line='case ":${PATH-}:" in *":$HOME/.local/x-cmd:"*) ;; *) export PATH="$HOME/.local/x-cmd:${PATH-}" ;; esac'
case "$current_shell" in
  bash)
    add_path_config "$HOME/.bashrc" "$path_line"
    if [ -f "$HOME/.bash_profile" ]; then
      login_config="$HOME/.bash_profile"
    elif [ -f "$HOME/.bash_login" ]; then
      login_config="$HOME/.bash_login"
    elif [ -f "$HOME/.profile" ]; then
      login_config="$HOME/.profile"
    else
      login_config="$HOME/.bash_profile"
    fi
    add_path_config "$login_config" "$path_line"
    ;;
  zsh)
    add_path_config "${ZDOTDIR:-$HOME}/.zshrc" "$path_line"
    ;;
  fish)
    add_path_config "${XDG_CONFIG_HOME:-$HOME/.config}/fish/config.fish" \
      'contains -- "$HOME/.local/x-cmd" $PATH; or set -gx PATH "$HOME/.local/x-cmd" $PATH'
    ;;
  sh)
    add_path_config "$HOME/.profile" "$path_line"
    ;;
  *)
    echo "Could not detect a supported shell. Add ${INSTALL_DIR} to PATH manually." >&2
    exit 1
    ;;
esac
echo "Restart your shell or source its configuration to use x-cmd."