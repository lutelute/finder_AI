#!/bin/sh
# Makes the 'FinderAI Local Signing' identity usable without human surgery.
# build-workspace-app.sh calls this before signing; running it by hand is fine.
#
# The identity lives in the login keychain (create-signing-identity.sh says why
# it left its dedicated keychain). Three states are handled:
#   - the dedicated keychain of the earlier design is still around: retire it
#     and create the identity anew. Never probe first. codesign against that
#     keychain while it is locked raises "codesign wants to use the
#     finderai-signing keychain" on the owner's screen and blocks until it is
#     answered, and nothing answers it: on 2026-12-11 the file on disk still
#     decrypted with the scripted password while securityd refused it;
#   - the identity is missing: create it;
#   - the identity is there but codesign cannot use it: say so and stop. In the
#     login keychain that means the "Always Allow" dialog was denied or closed,
#     not that the key is broken. Replacing the certificate would not help and
#     would cost the folder-access grants of every app signed with it.
# A new identity means a new certificate, so macOS re-asks for folder access
# once, for this app and for the other local apps that sign with it.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
CN="FinderAI Local Signing"
LEGACY_KEYCHAIN="$HOME/Library/Keychains/finderai-signing.keychain-db"

# Signs a throwaway copy of /bin/ls; succeeds when the signature was made.
# codesign blocks while macOS shows a keychain dialog, so say so after a few
# seconds: a silent wait is how that dialog gets lost behind other windows.
probe_signing() {
    PROBE=$(mktemp "${TMPDIR:-/tmp}/finderai-sign-probe.XXXXXX")
    cp /bin/ls "$PROBE"
    codesign --force --sign "$CN" --timestamp=none "$PROBE" >/dev/null 2>&1 &
    PROBE_PID=$!
    WAITED=0
    while kill -0 "$PROBE_PID" 2>/dev/null; do
        sleep 1
        WAITED=$((WAITED + 1))
        if [ "$WAITED" -eq 5 ]; then
            echo "==> codesign is waiting on a macOS keychain dialog (it may be behind" >&2
            echo "    other windows): \"codesign wants to sign using key '$CN'\"." >&2
            echo "    Enter your Mac login password and press \"Always Allow\"." >&2
        fi
    done
    PROBE_RC=0
    wait "$PROBE_PID" || PROBE_RC=$?
    rm -f "$PROBE"
    return "$PROBE_RC"
}

has_identity() {
    security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$CN\""
}

if [ -f "$LEGACY_KEYCHAIN" ]; then
    echo "==> Retiring the dedicated signing keychain; the identity moves to the"
    echo "    login keychain. macOS will ask to change the trust settings."
    # Best-effort: a trust setting that cannot be removed is only untidy, and
    # the keychain itself is deleted by full path either way.
    "$ROOT/scripts/remove-signing-identity.sh" || true
    if [ -f "$LEGACY_KEYCHAIN" ]; then
        echo "Could not remove $LEGACY_KEYCHAIN." >&2
        exit 1
    fi
elif has_identity; then
    if probe_signing; then
        exit 0
    fi
    echo "'$CN' is in your keychain, but codesign could not use it." >&2
    echo "If macOS showed a dialog, run this script again, enter your Mac login" >&2
    echo "password and press \"Always Allow\". To start over instead:" >&2
    echo "    scripts/remove-signing-identity.sh && scripts/create-signing-identity.sh" >&2
    exit 1
elif security find-identity -p codesigning 2>/dev/null | grep -qF "\"$CN\""; then
    # Installed but not valid: trust was removed, the certificate expired, or
    # an earlier run was interrupted between importing and trusting it.
    echo "==> An unusable '$CN' is left over; replacing it."
    "$ROOT/scripts/remove-signing-identity.sh" || true
else
    echo "==> No signing identity; creating one."
fi

"$ROOT/scripts/create-signing-identity.sh"

has_identity || {
    echo "The identity was not registered. Check the output above." >&2
    exit 1
}
echo "==> Signing identity is healthy."
