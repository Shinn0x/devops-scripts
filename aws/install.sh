#!/usr/bin/env bash
# Symlink every script in bin/ into ~/.local/bin (or the directory given as $1).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
BIN_DIR="${1:-$HOME/.local/bin}"

mkdir -p "$BIN_DIR"

for script in "$ROOT_DIR"/bin/*; do
  [[ -f "$script" ]] || continue
  target="$BIN_DIR/$(basename "$script")"

  # Never overwrite a real file that something else put there
  if [[ -e "$target" && ! -L "$target" ]]; then
    echo "Skipping $target: a regular file already exists there" >&2
    continue
  fi

  chmod +x "$script"
  ln -sfn "$script" "$target"
  echo "Linked $target -> $script"
done

case ":$PATH:" in
  *":$BIN_DIR:"*) ;;
  *) echo "Note: $BIN_DIR is not in your PATH" >&2 ;;
esac
