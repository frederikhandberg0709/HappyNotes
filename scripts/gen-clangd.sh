#!/usr/bin/env bash
# Generates apps/desktop/.clangd so clangd (Zed, VS Code, ...) can find Qt and
# the cxx-qt generated headers. Re-run after `cargo build` if paths change.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
qmake="${QMAKE:-$(command -v qmake6 || command -v qmake)}"
qt_libs="$("$qmake" -query QT_INSTALL_LIBS)"
qt_headers="$("$qmake" -query QT_INSTALL_HEADERS)"

# Newest cxx-qt include dir (build hashes change between builds).
gen_inc="$(ls -td "$root"/target/*/build/notes-desktop-*/out/cxxqtbuild/include 2>/dev/null | head -1 || true)"
[ -n "$gen_inc" ] || { echo "No cxx-qt output found; run 'cargo build -p notes-desktop' first." >&2; exit 1; }

modules=(Core Gui Qml QmlIntegration Quick Network Multimedia WebEngineQuick Widgets)
{
  echo "CompileFlags:"
  echo "  Add:"
  echo "    - -std=c++20"
  echo "    - -F$qt_libs"
  echo "    - -I$root/apps/desktop/src"
  echo "    - -I$gen_inc"
  [ -d "$qt_headers" ] && echo "    - -I$qt_headers"
  for m in "${modules[@]}"; do
    for d in "$qt_libs/Qt$m.framework/Headers" "$qt_headers/Qt$m"; do
      [ -d "$d" ] && echo "    - -I$d"
    done
  done
} > "$root/apps/desktop/.clangd"
echo "Wrote $root/apps/desktop/.clangd (generated headers: $gen_inc)"
