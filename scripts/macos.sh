#!/usr/bin/env bash
# The macOS app's headless commands. Every subcommand runs from the repository root, prints each
# command before it runs it, and stops at the first failure. Build output stays inside the
# checkout (AGENTS.md): tmp/target-swift for SwiftPM, tmp/target-xcode for xcodebuild.
#
#   scripts/macos.sh gen       generate DiskyBar.xcodeproj from project.yml
#   scripts/macos.sh test      swift test of the DiskyKit package
#   scripts/macos.sh build     gen, then the Debug app build
#   scripts/macos.sh app       gen, then the Release build, copied to tmp/app/DiskyBar.app
#   scripts/macos.sh install   app, then copied to /Applications/DiskyBar.app (not running)
#   scripts/macos.sh icon      regenerate AppBundle/AppIcon.icns
#
# Every xcodebuild build is ad-hoc signed (CODE_SIGN_IDENTITY=- with no team), never
# CODE_SIGNING_ALLOWED=NO: a linker-signed bundle does not bind its Info.plist and cannot post
# notifications.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

project=DiskyBar.xcodeproj
derived=tmp/target-xcode
signing=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)

run() {
    printf '+ %s\n' "$*" >&2
    "$@"
}

die() {
    printf 'scripts/macos.sh: %s\n' "$*" >&2
    exit 1
}

cmd_gen() {
    run xcodegen generate --spec project.yml --project .
}

cmd_test() {
    run swift test --scratch-path tmp/target-swift
}

xcodebuild_app() {
    local configuration=$1 destination=$2 action=$3
    run xcodebuild -project "$project" -scheme DiskyBar -configuration "$configuration" \
        -destination "$destination" -derivedDataPath "$derived" "${signing[@]}" "$action"
}

cmd_build() {
    cmd_gen
    xcodebuild_app Debug 'platform=macOS,arch=arm64' build
}

# Debug-only code must not reach a Release build: the launch hooks' variable names are compiled in
# under `#if DEBUG` only. Byte-wise (LC_ALL=C, -a): under a UTF-8 locale BSD grep does not match
# inside a binary.
debug_only_markers=(
    DISKYBAR_DEFAULTS_SUITE
    DISKYBAR_STORE
    DISKYBAR_TEST_OPEN_POPOVER
    DISKYBAR_SKIP_LOGIN_ITEM
)

check_release_has_no_debug_hooks() {
    local dir=$1 marker
    for marker in "${debug_only_markers[@]}"; do
        if LC_ALL=C grep -rqaF "$marker" "$dir"; then
            die "the Release app contains the Debug-only $marker"
        fi
    done
}

cmd_app() {
    cmd_gen
    xcodebuild_app Release 'generic/platform=macOS' build
    check_release_has_no_debug_hooks "$derived/Build/Products/Release/DiskyBar.app/Contents/MacOS"
    run rm -rf tmp/app/DiskyBar.app
    run mkdir -p tmp/app
    run ditto "$derived/Build/Products/Release/DiskyBar.app" tmp/app/DiskyBar.app
    printf 'built tmp/app/DiskyBar.app\n'
}

cmd_install() {
    if pgrep -f '/Applications/DiskyBar.app/Contents/MacOS/DiskyBar' >/dev/null; then
        die "DiskyBar is running from /Applications; quit it (popover > Quit) and run this again"
    fi
    cmd_app
    run rm -rf /Applications/DiskyBar.app
    run ditto tmp/app/DiskyBar.app /Applications/DiskyBar.app
    printf 'installed /Applications/DiskyBar.app\n'
}

cmd_icon() {
    local work=tmp/macos-icon
    run rm -rf "$work"
    run mkdir -p "$work"
    run swift scripts/macos-icon.swift "$work/AppIcon.iconset"
    run iconutil -c icns "$work/AppIcon.iconset" -o AppBundle/AppIcon.icns
}

case "${1:-}" in
    gen) cmd_gen ;;
    test) cmd_test ;;
    build) cmd_build ;;
    app) cmd_app ;;
    install) cmd_install ;;
    icon) cmd_icon ;;
    *) die "usage: scripts/macos.sh gen|test|build|app|install|icon" ;;
esac
