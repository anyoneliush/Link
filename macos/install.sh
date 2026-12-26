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

cli_target="$app/Contents/MacOS/Link"
if [[ -d /usr/local/bin && -w /usr/local/bin ]]; then
    ln -sf "$cli_target" /usr/local/bin/lk
    printf 'Installed %s (CLI: /usr/local/bin/lk)\n' "$app"
elif [[ -d /opt/homebrew/bin && -w /opt/homebrew/bin ]]; then
    ln -sf "$cli_target" /opt/homebrew/bin/lk
    printf 'Installed %s (CLI: /opt/homebrew/bin/lk)\n' "$app"
else
    mkdir -p "$HOME/.local/bin"
    ln -sf "$cli_target" "$HOME/.local/bin/lk"
    printf 'Installed %s (CLI: %s/.local/bin/lk)\n' "$app" "$HOME"
fi
