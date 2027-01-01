#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TAILRTC_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CONFIG_FILE="$TAILRTC_DIR/third_party/mbedtls_tailrtc_config.h"
CNG_ALT_DIR="$TAILRTC_DIR/third_party/cng_alt"

export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

MBEDTLS_VERSION="3.6.4"
MBEDTLS_TARBALL="mbedtls-${MBEDTLS_VERSION}.tar.bz2"
MBEDTLS_URL="https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-${MBEDTLS_VERSION}/${MBEDTLS_TARBALL}"
MBEDTLS_SHA256="ec35b18a6c593cf98c3e30db8b98ff93e8940a8c4e690e66b41dfc011d678110"

CC_NAME="${MINGW_CC:-x86_64-w64-mingw32-gcc}"
CC_BIN="$(command -v "$CC_NAME" || true)"
if [[ -z "$CC_BIN" ]]; then
    echo "Error: $CC_NAME is required (Homebrew: brew install mingw-w64)." >&2
    exit 1
fi
for tool in cmake curl tar; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "Error: $tool is required." >&2
        exit 1
    fi
done

DEPS_DIR="$TAILRTC_DIR/.deps"
CACHE_DIR="$DEPS_DIR/cache"
SRC_PARENT="$DEPS_DIR/src"
SRC_DIR="$SRC_PARENT/mbedtls-${MBEDTLS_VERSION}"
BUILD_DIR="$DEPS_DIR/build-mbedtls-${MBEDTLS_VERSION}-mingw-x64"
BUILD_SRV_DIR="$DEPS_DIR/build-mbedtls-srv-${MBEDTLS_VERSION}-mingw-x64"
DEFAULT_PREFIX="$DEPS_DIR/mbedtls-min-mingw-x64"
PREFIX="${TAILRTC_MBEDTLS_PREFIX:-$DEFAULT_PREFIX}"
STAMP_FILE="$PREFIX/.tailrtc-mbedtls-mingw-stamp"

sha256_file() {
    shasum -a 256 "$1" | awk '{print $1}'
}

CONFIG_HASH="$(sha256_file "$CONFIG_FILE")"
ALT_HASH=""
for alt_h in "$CNG_ALT_DIR"/*.h; do
    [[ -f "$alt_h" ]] || continue
    ALT_HASH+="$(basename "$alt_h"):$(sha256_file "$alt_h"),"
done
SCRIPT_HASH="$(sha256_file "$SCRIPT_DIR/build_mbedtls_min_mingw.sh")"
CC_ID="$("$CC_BIN" --version | head -n 1)"
EXPECTED_STAMP="windows-x64:${MBEDTLS_VERSION}:${MBEDTLS_SHA256}:${CONFIG_HASH}:${ALT_HASH}:${SCRIPT_HASH}:${CC_ID}"

if [[ -f "$STAMP_FILE" && "$(cat "$STAMP_FILE")" == "$EXPECTED_STAMP" && \
      -f "$PREFIX/lib/libmbedtls_srv.a" && \
      -f "$PREFIX/lib/libmbedtls.a" && \
      -f "$PREFIX/lib/libmbedx509.a" && \
      -f "$PREFIX/lib/libmbedcrypto.a" && \
      -f "$PREFIX/include/mbedtls/build_info.h" ]]; then
    echo "Minimal Windows x64 Mbed TLS ${MBEDTLS_VERSION} is already up to date at $PREFIX"
    exit 0
fi

if [[ -e "$PREFIX" && ! -f "$STAMP_FILE" ]]; then
    echo "Error: refusing to replace non-Mbed-TLS directory at $PREFIX" >&2
    exit 1
fi

mkdir -p "$CACHE_DIR" "$SRC_PARENT"
TARBALL_PATH="$CACHE_DIR/$MBEDTLS_TARBALL"

if [[ -f "$TARBALL_PATH" ]] && [[ "$(sha256_file "$TARBALL_PATH")" != "$MBEDTLS_SHA256" ]]; then
    echo "Cached Mbed TLS tarball checksum mismatch; re-downloading..." >&2
    rm -f "$TARBALL_PATH"
fi

if [[ ! -f "$TARBALL_PATH" ]]; then
    echo "Downloading Mbed TLS ${MBEDTLS_VERSION} (~5 MB)..."
    TMP_TARBALL="$TARBALL_PATH.tmp.$$"
    trap 'rm -f "$TMP_TARBALL"' EXIT
    curl -fsSL --http1.1 --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 180 \
        -o "$TMP_TARBALL" "$MBEDTLS_URL"
    ACTUAL_SHA="$(sha256_file "$TMP_TARBALL")"
    if [[ "$ACTUAL_SHA" != "$MBEDTLS_SHA256" ]]; then
        echo "Error: SHA-256 mismatch for $MBEDTLS_TARBALL (got $ACTUAL_SHA)." >&2
        exit 1
    fi
    mv -f "$TMP_TARBALL" "$TARBALL_PATH"
    trap - EXIT
fi

rm -rf "$SRC_DIR" "$BUILD_DIR" "$BUILD_SRV_DIR"
tar -xjf "$TARBALL_PATH" -C "$SRC_PARENT"
cp "$CONFIG_FILE" "$SRC_DIR/include/mbedtls/mbedtls_config.h"
cp "$CNG_ALT_DIR"/*.h "$SRC_DIR/include/mbedtls/"

CMAKE_COMMON=(
    -G "Unix Makefiles"
    -DCMAKE_SYSTEM_NAME=Windows
    -DCMAKE_SYSTEM_PROCESSOR=x86_64
    -DCMAKE_C_COMPILER="$CC_BIN"
    -DCMAKE_BUILD_TYPE=MinSizeRel
    -DCMAKE_INSTALL_PREFIX="$PREFIX"
    -DENABLE_TESTING=OFF
    -DENABLE_PROGRAMS=OFF
    -DUSE_STATIC_MBEDTLS_LIBRARY=ON
    -DUSE_SHARED_MBEDTLS_LIBRARY=OFF
    -DMBEDTLS_FATAL_WARNINGS=OFF
)
JOBS="$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"

echo "Configuring minimal Windows x64 Mbed TLS ${MBEDTLS_VERSION}..."
cmake -S "$SRC_DIR" -B "$BUILD_DIR" "${CMAKE_COMMON[@]}" \
    -DCMAKE_C_FLAGS="-Os -ffunction-sections -fdata-sections -DNDEBUG"
cmake --build "$BUILD_DIR" --parallel "$JOBS"
rm -rf "$PREFIX"
cmake --install "$BUILD_DIR"

echo "Configuring DTLS-server-only Mbed TLS..."
cmake -S "$SRC_DIR" -B "$BUILD_SRV_DIR" "${CMAKE_COMMON[@]}" \
    -DCMAKE_C_FLAGS="-Os -ffunction-sections -fdata-sections -DNDEBUG -DTAILRTC_DTLS_SERVER_ONLY=1"
cmake --build "$BUILD_SRV_DIR" --target mbedtls --parallel "$JOBS"
cp "$BUILD_SRV_DIR/library/libmbedtls.a" "$PREFIX/lib/libmbedtls_srv.a"

printf '%s\n' "$EXPECTED_STAMP" > "$STAMP_FILE"
rm -rf "$BUILD_DIR" "$BUILD_SRV_DIR"

echo "Installed Windows x64 Mbed TLS to $PREFIX:"
ls -lh "$PREFIX/lib/"libmbed*.a
