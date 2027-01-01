#!/usr/bin/env bash
set -euo pipefail

VERSION="2.0.0"
CACHE="${LINK_WIN_MINGW_CACHE:-$HOME/Library/Caches/LinkWindowsBuild}"

usage() {
    cat <<'EOF'
Usage: windows/build-mingw.sh [--version X.Y.Z] [--cache DIR]

Cross-compiles the Windows x64 host, lk CLI, and installer bootstrap on macOS
using Homebrew's x86_64-w64-mingw32 toolchain. The resulting binaries are
unsigned and are written to <cache>/build-x64.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="${2:?missing version}"; shift 2 ;;
        --cache) CACHE="${2:?missing cache directory}"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
for tool in cmake python3 x86_64-w64-mingw32-gcc x86_64-w64-mingw32-g++ x86_64-w64-mingw32-windres; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Error: missing $tool. Install CMake, Python 3, and Homebrew mingw-w64." >&2
        exit 1
    fi
done

CC="$(command -v x86_64-w64-mingw32-gcc)"
CXX="$(command -v x86_64-w64-mingw32-g++)"
WINDRES="$(command -v x86_64-w64-mingw32-windres)"
CMAKE="$(command -v cmake)"

CACHE="$(mkdir -p "$CACHE" && cd "$CACHE" && pwd)"
BUILD_DIR="$CACHE/build-x64"
MBED_PREFIX="${TAILRTC_MBEDTLS_PREFIX:-$ROOT/tailrtc/.deps/mbedtls-min-mingw-x64}"
LOG_DIR="$CACHE/logs"
mkdir -p "$LOG_DIR"

echo "Building Windows x64 Mbed TLS on $(uname -sm)..."
if ! TAILRTC_MBEDTLS_PREFIX="$MBED_PREFIX" "$ROOT/tailrtc/scripts/build_mbedtls_min_mingw.sh" \
        >"$LOG_DIR/mbedtls.log" 2>&1; then
    tail -n 50 "$LOG_DIR/mbedtls.log" >&2
    exit 1
fi
tail -n 2 "$LOG_DIR/mbedtls.log"

echo "Preparing MinGW WinRT header compatibility overlay..."
SYSROOT="$("$CC" -print-sysroot)"
if [[ -f "$SYSROOT/x86_64-w64-mingw32/include/windows.foundation.h" ]]; then
    FOUNDATION_HEADER="$SYSROOT/x86_64-w64-mingw32/include/windows.foundation.h"
elif [[ -f "$SYSROOT/include/windows.foundation.h" ]]; then
    FOUNDATION_HEADER="$SYSROOT/include/windows.foundation.h"
else
    echo "Error: could not locate windows.foundation.h under $SYSROOT." >&2
    exit 1
fi
OVERLAY="$CACHE/mingw-include-overlay"
mkdir -p "$OVERLAY"
python3 - "$FOUNDATION_HEADER" "$OVERLAY/windows.foundation.h" <<'PY'
from pathlib import Path
import sys

src, dst = map(Path, sys.argv[1:])
text = src.read_text()
marker = "#ifndef ____FIReference_1_boolean_INTERFACE_DEFINED__"
end_marker = "#endif  /* ____FIReference_1_boolean_INTERFACE_DEFINED__ */"
if marker in text and "IReference<BYTE >" in text:
    start = text.index(marker)
    end = text.index(end_marker, start) + len(end_marker)
    text = (text[:start]
            + "/* MinGW 14 duplicate IReference<boolean> (same C++ type as IReference<BYTE>) omitted. */"
            + text[end:])
    print("Patched duplicate IReference<boolean> specialization in cached header copy.")
else:
    print("MinGW WinRT headers do not need the IReference<boolean> workaround.")
if not dst.exists() or dst.read_text() != text:
    dst.write_text(text)
PY

echo "Configuring Windows x64 build ($VERSION)..."
TAILRTC_MBEDTLS_PREFIX="$MBED_PREFIX" "$CMAKE" -S "$ROOT/windows" -B "$BUILD_DIR" \
    -G "Unix Makefiles" \
    -DCMAKE_SYSTEM_NAME=Windows \
    -DCMAKE_SYSTEM_PROCESSOR=x86_64 \
    -DCMAKE_C_COMPILER="$CC" \
    -DCMAKE_CXX_COMPILER="$CXX" \
    -DCMAKE_RC_COMPILER="$WINDRES" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_CXX_FLAGS="-I$OVERLAY" \
    -DTAILREMOTE_VERSION="$VERSION" \
    -DTAILREMOTE_BUILD_TESTS=OFF \
    -DTAILREMOTE_HTTP_TESTS=OFF \
    -DTAILREMOTE_SETUP_PAYLOAD=

JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"
echo "Compiling Windows x64 targets with $JOBS jobs..."
"$CMAKE" --build "$BUILD_DIR" --parallel "$JOBS" 2>&1 | tee "$LOG_DIR/build.log"

for doc in LICENSE THIRD_PARTY_LICENSES.md; do
    if [[ -f "$ROOT/$doc" ]]; then
        cp "$ROOT/$doc" "$BUILD_DIR/$doc"
    fi
done

for binary in Link.exe lk.exe LinkSetup.exe; do
    if [[ ! -f "$BUILD_DIR/$binary" ]]; then
        echo "Error: missing build output $BUILD_DIR/$binary" >&2
        exit 1
    fi
done

echo "Windows x64 build complete: $BUILD_DIR"
