#!/bin/zsh
# SPDX-License-Identifier: AGPL-3.0-only
# This script is also shipped as Install.command alongside the Development folder.
set -euo pipefail
here="${0:A:h}"
source_dir="$here/Development/Github/Framelift"
if [[ ! -d "$source_dir" && -f "$here/install.sh" ]]; then
  source_dir="${here:h}"
fi
case "${1:-}" in
  --help|-h)
    print -r -- "zsh Install.command [--copy-only | --build-only]"
    print -r -- "По умолчанию копирует проект в ~/Development/Github, собирает и открывает ~/Applications/Motion60.app."
    exit 0 ;;
  --copy-only|--build-only|'') ;;
  *) print -u2 -- "Неизвестный параметр. Используй --help."; exit 2 ;;
esac
(( $# <= 1 )) || exit 2
if [[ "${1:-}" != --copy-only ]]; then
  [[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || {
    print -u2 -- "Для сборки открой этот файл на Mac с Apple Silicon. В Terminal должен быть выключен режим Rosetta."
    exit 1
  }
fi
[[ -s "$source_dir/Package.swift" && -s "$source_dir/scripts/install.sh" && -s "$source_dir/Sources/Framelift/App/MotionProfile.swift" ]] || {
  print -u2 -- "Не найден проект Motion60. Распакуй ZIP целиком и оставь Install.command рядом с папкой Development."
  exit 1
}
parent="$HOME/Development/Github"
mkdir -p "$parent"
destination="$parent/Framelift"
if [[ "${source_dir:A}" != "${destination:A}" ]]; then
  if ! mkdir "$destination" 2>/dev/null; then
    [[ -e "$destination" || -L "$destination" ]] || { print -u2 -- "Не удалось создать $destination"; exit 1; }
    destination="$(mktemp -d "$parent/Motion60-1.2.0.XXXXXX")"
    print -r -- "Папка Framelift уже занята. Сохраняю проект отдельно."
  fi
  # Existing directories are never merged or removed. Only project sources are in the ZIP.
  cp -R "$source_dir/." "$destination/"
fi
cd "$destination"
print -r -- "Проект — $destination"
print -r -- "Повторная сборка в этой же папке — zsh \"$destination/scripts/install.sh\""
[[ "${1:-}" != --copy-only ]] || exit 0
print -r -- "Для первой сборки нужны инструменты Xcode, Homebrew и интернет."
exec /bin/zsh "$destination/scripts/install.sh" "$@"
