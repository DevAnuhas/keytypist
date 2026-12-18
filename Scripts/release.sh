#!/bin/bash
# Local distribution pipeline only. Publishing to GitHub is a separate explicit action.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd -P)"
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
if [ "${1:-}" = --help ]; then
    cat <<'USAGE'
Usage: SIGN_IDENTITY=... DEVELOPMENT_TEAM=... KEYCHAIN_PROFILE=... Scripts/release.sh
Build/sign the arm64 app, notarize/staple it, create ZIP/DMG, notarize/staple the
DMG, calculate final checksums and generate the signed update feed. The KeyTypist
Sparkle signing key must already exist in the login Keychain. Receipts stay outside git. A timeout stops
the pipeline; use the printed notarize.sh --resume command, then package.sh.
Optionally set RELEASE_NOTES_FILE to a short Markdown file with bullets for the update popup.
This does not install, launch, tag, push or publish anything to GitHub.
USAGE
    exit 0
fi
[ "$#" -eq 0 ] || fail 'Unexpected argument; use --help.'
[ -n "${SIGN_IDENTITY:-}" ] && [ "$SIGN_IDENTITY" != - ] || fail 'Release requires SIGN_IDENTITY for Developer ID Application.'
[[ "${DEVELOPMENT_TEAM:-}" =~ ^[A-Z0-9]{10}$ ]] || fail 'Release requires DEVELOPMENT_TEAM.'
[ -n "${KEYCHAIN_PROFILE:-}" ] || fail 'Release requires an existing KEYCHAIN_PROFILE; never pass credentials.'
RELEASE=1 CONFIG=Release "$ROOT/Scripts/build.sh" app
"$ROOT/Scripts/notarize.sh" app "$ROOT/dist/KeyTypist.app"
"$ROOT/Scripts/package.sh"
version="$(plutil -extract CFBundleShortVersionString raw -o - "$ROOT/dist/KeyTypist.app/Contents/Info.plist")"
"$ROOT/Scripts/notarize.sh" dmg "$ROOT/dist/KeyTypist-$version-arm64.dmg"
"$ROOT/Scripts/package.sh" --verify
appcast_arguments=(--app "$ROOT/dist/KeyTypist.app" --archive "$ROOT/dist/KeyTypist-$version-arm64.dmg")
if [ -n "${RELEASE_NOTES_FILE:-}" ]; then appcast_arguments+=(--notes "$RELEASE_NOTES_FILE"); fi
python3 "$ROOT/Scripts/appcast.py" "${appcast_arguments[@]}"
