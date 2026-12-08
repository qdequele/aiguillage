#!/bin/bash
# Has Apple notarize an app or a disk image signed with a Developer ID, then staples the ticket to it,
# so Gatekeeper opens it without a warning, offline included.
# Usage: scripts/notarize.sh <path to .app or .dmg>...
#
# Credentials, one of:
#   NOTARY_PROFILE     a keychain profile made once with `xcrun notarytool store-credentials` (local use)
#   APPLE_API_KEY_PATH, APPLE_API_KEY_ID, APPLE_API_ISSUER_ID
#                      an App Store Connect API key (.p8 file, its key ID, the issuer ID)
#   APPLE_ID, APPLE_TEAM_ID, APPLE_APP_PASSWORD
#                      an Apple ID with an app-specific password
set -euo pipefail

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    CREDENTIALS=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${APPLE_API_KEY_PATH:-}" ]]; then
    CREDENTIALS=(--key "$APPLE_API_KEY_PATH" --key-id "${APPLE_API_KEY_ID:?}" --issuer "${APPLE_API_ISSUER_ID:?}")
elif [[ -n "${APPLE_ID:-}" ]]; then
    CREDENTIALS=(--apple-id "$APPLE_ID" --team-id "${APPLE_TEAM_ID:?}" --password "${APPLE_APP_PASSWORD:?}")
else
    echo "no notarization credentials: set NOTARY_PROFILE, APPLE_API_KEY_* or APPLE_ID* (see the top of $0)" >&2
    exit 2
fi
[[ $# -gt 0 ]] || { echo "usage: $0 <path to .app or .dmg>..." >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/aiguillage-notarize.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

for target in "$@"; do
    case "$target" in
        *.app)
            # notarytool takes archives, not folders. ditto keeps the signature intact.
            upload="$WORK/$(basename "$target" .app).zip"
            ditto -c -k --keepParent "$target" "$upload" ;;
        *.dmg) upload="$target" ;;
        *) echo "cannot notarize $target: not an .app or a .dmg" >&2; exit 2 ;;
    esac
    echo "Notarizing $target..."
    result="$WORK/result.json"
    xcrun notarytool submit "$upload" "${CREDENTIALS[@]}" --wait --timeout 30m --output-format json > "$result" || true
    id="$(plutil -extract id raw "$result" 2>/dev/null || true)"
    status="$(plutil -extract status raw "$result" 2>/dev/null || true)"
    if [[ "$status" != "Accepted" ]]; then
        echo "notarization of $target ended with: ${status:-no answer}" >&2
        cat "$result" >&2 || true
        # Apple's log names each file it refused and why.
        [[ -n "$id" ]] && xcrun notarytool log "$id" "${CREDENTIALS[@]}" >&2 || true
        exit 1
    fi
    xcrun stapler staple "$target"
    xcrun stapler validate "$target"
    case "$target" in
        *.app) spctl --assess --type execute --verbose=2 "$target" ;;
        *.dmg) spctl --assess --type open --context context:primary-signature --verbose=2 "$target" ;;
    esac
    echo "Notarized and stapled $target"
done
