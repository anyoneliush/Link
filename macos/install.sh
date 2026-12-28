#!/bin/bash
set -eu
cd "$(dirname "$0")"
./build.sh
app="$HOME/Applications/Link.app"
mkdir -p "$HOME/Applications"
if [[ -e "$app" ]] && [[ "$(defaults read "$app/Contents/Info" CFBundleIdentifier)" != com.anyoneliush.link ]]; then
    echo "Another app occupies $app." >&2
    exit 1
fi
rsync -a --delete .build/Link.app/ "$app/"
codesign --verify --deep --strict "$app"

install_lk() {
    local dir="$1"
    local cli="$dir/lk"
    mkdir -p "$dir"
    cat > "$cli" <<EOF
#!/bin/sh
# Link CLI wrapper (managed by Link.app)
APP="$app"
BIN="\$APP/Contents/MacOS/Link"
if [ "\$#" -eq 0 ]; then
    if /usr/bin/pgrep -f "^\$BIN( |\$)" >/dev/null 2>&1; then
        exec "\$BIN"
    fi
    exec "\$BIN" start
fi
exec "\$BIN" "\$@"
EOF
    chmod 755 "$cli"
    printf 'Installed %s (CLI: %s)\n' "$app" "$cli"
}

if [[ -d /usr/local/bin && -w /usr/local/bin ]]; then
    install_lk /usr/local/bin
elif [[ -d /opt/homebrew/bin && -w /opt/homebrew/bin ]]; then
    install_lk /opt/homebrew/bin
else
    install_lk "$HOME/.local/bin"
fi
