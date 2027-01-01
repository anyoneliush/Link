#!/usr/bin/env bash
set -euo pipefail

VERSION="2.0.0"
CACHE="${LINK_WIN_MINGW_CACHE:-$HOME/Library/Caches/LinkWindowsBuild}"
OUTPUT_DIR=""
SKIP_BUILD=0

usage() {
    cat <<'EOF'
Usage: windows/release-mingw.sh [--version X.Y.Z] [--cache DIR] [--output-dir DIR] [--skip-build]

Builds the unsigned Windows x64 portable ZIP and single-file setup.exe with the
MinGW cross toolchain. Outputs default to dist/. The release Python dependency
(zopfli) is installed into a private venv under the build cache when missing.
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version) VERSION="${2:?missing version}"; shift 2 ;;
        --cache) CACHE="${2:?missing cache directory}"; shift 2 ;;
        --output-dir) OUTPUT_DIR="${2:?missing output directory}"; shift 2 ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
CACHE="$(mkdir -p "$CACHE" && cd "$CACHE" && pwd)"
OUTPUT_DIR="${OUTPUT_DIR:-$ROOT/dist}"
OUTPUT_DIR="$(mkdir -p "$OUTPUT_DIR" && cd "$OUTPUT_DIR" && pwd)"
BUILD_DIR="$CACHE/build-x64"
MBED_PREFIX="${TAILRTC_MBEDTLS_PREFIX:-$ROOT/tailrtc/.deps/mbedtls-min-mingw-x64}"
CMAKE="$(command -v cmake)"
PYTHON="${PYTHON:-python3}"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
    "$ROOT/windows/build-mingw.sh" --version "$VERSION" --cache "$CACHE"
fi
for require in "$BUILD_DIR/Link.exe" "$BUILD_DIR/lk.exe" "$BUILD_DIR/LinkSetup.exe" "$BUILD_DIR/Web"; do
    if [[ ! -e "$require" ]]; then
        echo "Error: missing build input $require (run without --skip-build first)." >&2
        exit 1
    fi
done

if ! "$PYTHON" -c 'import zopfli' >/dev/null 2>&1; then
    VENV="$CACHE/python-release"
    if [[ ! -x "$VENV/bin/python" ]]; then
        "$PYTHON" -m venv "$VENV"
    fi
    echo "Installing Windows release packaging dependency (zopfli)..."
    "$VENV/bin/python" -m pip install --disable-pip-version-check --quiet \
        -r "$ROOT/windows/requirements-release.txt"
    PYTHON="$VENV/bin/python"
fi
if ! "$PYTHON" -c 'import zopfli' >/dev/null 2>&1; then
    echo "Error: running $PYTHON lacks the zopfli module required by package_payload.py zip." >&2
    exit 1
fi

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/link-win-package.XXXXXX")"
ZIP_NAME="Link-$VERSION-windows-x64.zip"
SETUP_NAME="Link-$VERSION-windows-x64-setup.exe"
ZIP_PATH="$OUTPUT_DIR/$ZIP_NAME"
SETUP_PATH="$OUTPUT_DIR/$SETUP_NAME"
TMP_ZIP="$OUTPUT_DIR/.$ZIP_NAME.tmp.$$"
TMP_SETUP="$OUTPUT_DIR/.$SETUP_NAME.tmp.$$"
TMP_SHA="$OUTPUT_DIR/.SHA256SUMS.txt.tmp.$$"
cleanup() {
    rm -rf "$STAGE"
    rm -f "$TMP_ZIP" "$TMP_SETUP" "$TMP_SHA"
}
trap cleanup EXIT
OUT_STAGE="$STAGE/out"
mkdir -p "$OUT_STAGE"
STAGE_ZIP="$OUT_STAGE/$ZIP_NAME"
STAGE_SETUP="$OUT_STAGE/$SETUP_NAME"
BUNDLE="$STAGE/Link"
mkdir -p "$BUNDLE"
cp "$BUILD_DIR/Link.exe" "$BUILD_DIR/lk.exe" "$BUNDLE/"
cp -R "$BUILD_DIR/Web" "$BUNDLE/Web"
rm -f "$BUNDLE/Web/icon-180.png"
for doc in LICENSE THIRD_PARTY_LICENSES.md; do
    if [[ -f "$BUILD_DIR/$doc" ]]; then
        cp "$BUILD_DIR/$doc" "$BUNDLE/$doc"
    fi
done

echo "Creating portable ZIP and TRL2 installer payload..."
"$PYTHON" "$ROOT/windows/package_payload.py" zip "$BUNDLE" "$STAGE_ZIP"
"$PYTHON" "$ROOT/windows/package_payload.py" payload "$BUNDLE" "$STAGE/payload.trl2"
printf '201 RCDATA "%s"\n' "$STAGE/payload.trl2" > "$STAGE/payload.rc"

echo "Linking installer with embedded payload..."
TAILRTC_MBEDTLS_PREFIX="$MBED_PREFIX" "$CMAKE" -S "$ROOT/windows" -B "$BUILD_DIR" \
    -DTAILREMOTE_SETUP_PAYLOAD="$STAGE/payload.rc"
"$CMAKE" --build "$BUILD_DIR" --target LinkSetup --parallel \
    "$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)"

"$PYTHON" - "$BUILD_DIR/LinkSetup.exe" "$STAGE/payload.trl2" <<'PY'
from pathlib import Path
import sys

exe = Path(sys.argv[1]).read_bytes()
payload = Path(sys.argv[2]).read_bytes()
if payload not in exe:
    raise SystemExit("embedded installer payload was not found in LinkSetup.exe")
print(f"Verified embedded TRL2 payload: {len(payload)} bytes")
PY

cp "$BUILD_DIR/LinkSetup.exe" "$STAGE_SETUP"

"$PYTHON" - "$STAGE_ZIP" <<'PY'
import sys
import zipfile

required = {
    "Link/Link.exe",
    "Link/lk.exe",
    "Link/Web/index.html",
    "Link/LICENSE",
    "Link/THIRD_PARTY_LICENSES.md",
}
with zipfile.ZipFile(sys.argv[1]) as archive:
    names = {name for name in archive.namelist() if not name.endswith("/")}
    missing = required - names
    if missing:
        raise SystemExit(f"portable ZIP is missing: {sorted(missing)}")
    bad = archive.testzip()
    if bad:
        raise SystemExit(f"portable ZIP CRC failure: {bad}")
print(f"Verified portable ZIP: {len(names)} files")
PY

"$PYTHON" - "$STAGE_ZIP" "$STAGE_SETUP" <<'PY'
from hashlib import sha256
from pathlib import Path
import sys

paths = [Path(arg) for arg in sys.argv[1:]]
lines = [f"{sha256(path.read_bytes()).hexdigest()}  {path.name}" for path in paths]
sums = paths[0].parent / "SHA256SUMS.txt"
sums.write_text("\n".join(lines) + "\n")
print("\n".join(lines))
PY

cp -f "$STAGE_ZIP" "$TMP_ZIP"
mv -f "$TMP_ZIP" "$ZIP_PATH"
cp -f "$STAGE_SETUP" "$TMP_SETUP"
mv -f "$TMP_SETUP" "$SETUP_PATH"
cp -f "$OUT_STAGE/SHA256SUMS.txt" "$TMP_SHA"
mv -f "$TMP_SHA" "$OUTPUT_DIR/SHA256SUMS.txt"

echo "Release artifacts in $OUTPUT_DIR:"
ls -lh "$ZIP_PATH" "$SETUP_PATH" "$OUTPUT_DIR/SHA256SUMS.txt"
