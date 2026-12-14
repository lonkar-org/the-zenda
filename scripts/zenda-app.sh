#!/usr/bin/env bash
# zenda-app.sh - build, test and install Zenda.app, the waving flag in the menu bar.
#
# Usage: scripts/zenda-app.sh { build [DIR] | test [DIR] | preview OUT.png [DIR]
#                              | picture | check-window [DIR] | run [DIR]
#                              | install | uninstall }
#        (or: just build | test | preview | picture | check-window | run | install | uninstall)
#   build      build DIR/Zenda.app, signed ad hoc; DIR defaults to dist
#   test       build, then run the app's self-test and print the load it reads
#   preview    build, then draw the waves to OUT.png and the window to
#              OUT-window.png, and the flat flag at 1 pixel per mm to
#              OUT-flat.png, no screen capture
#   picture    build, then draw the README's picture to docs/flag.png
#   check-window  build, then open, close and reopen the flag window on screen
#              and fail unless it drew a moving flag both times
#   run        build, then start it, replacing the copy that is running
#   install    build, copy to ~/Applications and start it
#   uninstall  quit it and remove it from ~/Applications
#
# Signing is ad hoc: the app is built on the machine it runs on, so it is never
# quarantined and needs no Developer ID. Turn "Open at Login" off in the menu
# before uninstalling, or macOS keeps a dead row in Login Items.
set -euo pipefail

self=${0##*/}
root=$(cd -- "$(dirname -- "$0")/.." && pwd)
label=org.lonkar.zenda
installed=$HOME/Applications/Zenda.app

die() { printf '%s: error: %s\n' "$self" "$1" >&2; exit 1; }
[[ $(uname -s) == Darwin ]] || die "macOS only"
command -v swiftc >/dev/null 2>&1 || die "swiftc not found; install the Xcode command line tools"

build() { # build DIR  -> DIR/Zenda.app
  local app=$1/Zenda.app tmp
  tmp=$(mktemp -d)
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  swiftc -O -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
    -o "$app/Contents/MacOS/Zenda" "$root"/Sources/*.swift
  "$app/Contents/MacOS/Zenda" --iconset "$tmp/Zenda.iconset"
  iconutil -c icns "$tmp/Zenda.iconset" -o "$app/Contents/Resources/Zenda.icns"
  rm -rf "$tmp"
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$label</string>
  <key>CFBundleName</key><string>Zenda</string>
  <key>CFBundleExecutable</key><string>Zenda</string>
  <key>CFBundleIconFile</key><string>Zenda</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
  codesign --force --sign - --identifier "$label" "$app" 2>/dev/null
  codesign --verify --strict "$app" || die "the signature on $app does not verify"
  printf 'built %s\n' "$app"
}

running_app() { # the .app that is running, or nothing
  local pid path
  pid=$(pgrep -x Zenda | head -1) || return 0
  path=$(ps -o comm= -p "$pid") || return 0
  printf '%s' "${path%/Contents/MacOS/Zenda}"
}

quit_running() {
  pkill -x Zenda || return 0
  for _ in {1..20}; do pgrep -x Zenda >/dev/null || return 0; sleep 0.1; done
  die "Zenda did not quit"
}

case ${1:-} in
  build) build "${2:-$root/dist}" ;;
  test)
    dir=${2:-$root/dist}
    build "$dir"
    "$dir/Zenda.app/Contents/MacOS/Zenda" --self-test
    "$dir/Zenda.app/Contents/MacOS/Zenda" --load
    ;;
  preview)
    out=${2:?usage: $self preview OUT.png [DIR]}
    dir=${3:-$root/dist}
    build "$dir"
    "$dir/Zenda.app/Contents/MacOS/Zenda" --preview "$out"
    "$dir/Zenda.app/Contents/MacOS/Zenda" --preview-window "${out%.png}-window.png"
    "$dir/Zenda.app/Contents/MacOS/Zenda" --flat "${out%.png}-flat.png"
    ;;
  picture)
    build "$root/dist"
    "$root/dist/Zenda.app/Contents/MacOS/Zenda" --picture "$root/docs/flag.png"
    ;;
  check-window)
    dir=${2:-$root/dist}
    build "$dir"
    # Only one copy can run, so the running one makes way and comes back after.
    was=$(running_app)
    quit_running
    status=0
    "$dir/Zenda.app/Contents/MacOS/Zenda" --check-window || status=$?
    [[ -z $was ]] || open "$was"
    exit "$status"
    ;;
  run)
    dir=${2:-$root/dist}
    build "$dir"
    quit_running
    open "$dir/Zenda.app"
    ;;
  install)
    tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
    build "$tmp"
    quit_running
    mkdir -p "$HOME/Applications"
    rm -rf "$installed"
    cp -R "$tmp/Zenda.app" "$installed"
    open "$installed"
    printf 'installed %s\n' "$installed"
    ;;
  uninstall)
    quit_running
    rm -rf "$installed"
    printf 'removed %s\n' "$installed"
    ;;
  *)
    sed -n '3,19p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 2
    ;;
esac
