#!/bin/sh
# Creates a self-signed code-signing identity so rebuilds keep their macOS
# folder-access grants.
#
# Why this exists
# ---------------
# `codesign --sign -` produces an ad-hoc signature whose designated requirement
# is the cdhash:
#
#     $ codesign -d -r- "FinderAI Workspace.app"
#     # designated => cdhash H"2fd174cc..."
#
# The cdhash changes on every build, so macOS sees each build as a different app
# and TCC drops the Desktop/Documents/Downloads grants. That is why opening a
# folder re-prompts with "システム設定を開く" after every rebuild.
#
# Signing with a stable certificate makes the requirement reference the
# certificate instead:
#
#     # designated => identifier "com.shigenoburyuto.finderai.workspace"
#     #               and certificate leaf H"..."
#
# which stays constant across rebuilds, so the grants persist.
#
# Why the login keychain
# ----------------------
# The key lives in your login keychain. An earlier version kept it in a
# dedicated keychain (finderai-signing) with a scripted password, so builds
# could authorise codesign without a dialog. That keychain was the problem: it
# kept ending up locked while macOS refused the scripted password (five times
# between 2026-07 and 2026-12; the last time the file on disk still decrypted
# with that password). Every build that then reached codesign — this app's, and
# other local apps that borrow this identity — raised "codesign wants to use
# the finderai-signing keychain", a dialog no password satisfied, over whatever
# the owner was doing and with no hint of which build had asked.
#
# The login keychain is open whenever you are logged in, and if macOS does ask
# about it, the answer is a password you already know.
#
# The price is one dialog, once per identity: the first signature asks
# "codesign wants to sign using key 'FinderAI Local Signing'". Enter your Mac
# login password and press "Always Allow". "Allow" alone asks again for every
# file that gets signed.
#
# What this changes on your machine
# ---------------------------------
# 1. Adds an RSA key and a self-signed certificate ("FinderAI Local Signing",
#    code signing only) to your login keychain. Only codesign and security are
#    on the key's access list.
# 2. Marks that one certificate as trusted for code signing in your *user*
#    trust settings (macOS asks for your password or Touch ID).
# 3. Signs a throwaway file, so the "Always Allow" dialog comes up now and not
#    in the middle of a build.
#
# Step 2 is a real change to your code-signing trust: anything signed by this
# certificate is trusted for code signing by your user account. The private key
# never leaves this machine and is not committed. Undo everything with:
#
#     scripts/remove-signing-identity.sh
#
# This identity is for local use. It does not replace a Developer ID: other
# machines will still refuse the app, and notarization is unaffected.

set -eu

CN="FinderAI Local Signing"
LOGIN_KEYCHAIN=$(security login-keychain 2>/dev/null |
    sed -n 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' | head -1)
[ -n "$LOGIN_KEYCHAIN" ] || LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
LEGACY_KEYCHAIN="$HOME/Library/Keychains/finderai-signing.keychain-db"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/finderai-signing.XXXXXX")
trap 'rm -rf "$WORK"' EXIT HUP INT TERM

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
            echo "     (codesign is waiting on a macOS keychain dialog; it may be behind other windows.)" >&2
        fi
    done
    PROBE_RC=0
    wait "$PROBE_PID" || PROBE_RC=$?
    rm -f "$PROBE"
    return "$PROBE_RC"
}

if [ -f "$LEGACY_KEYCHAIN" ]; then
    echo "The dedicated keychain from the earlier design is still here:" >&2
    echo "    $LEGACY_KEYCHAIN" >&2
    echo "Retire it first with scripts/remove-signing-identity.sh, or run" >&2
    echo "scripts/ensure-signing-identity.sh, which does both steps." >&2
    exit 1
fi

if security find-identity -v -p codesigning 2>/dev/null | grep -qF "\"$CN\""; then
    echo "'$CN' already exists. Nothing to do."
    echo "Re-create it from scratch with scripts/remove-signing-identity.sh first."
    exit 0
fi

# A leftover of the same name that is not valid (trust removed, expired) would
# make the name ambiguous once a second one is imported next to it.
if security find-identity -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null | grep -qF "\"$CN\""; then
    echo "An unusable '$CN' is already in your login keychain." >&2
    echo "Remove it with scripts/remove-signing-identity.sh, then run this again." >&2
    exit 1
fi

cat > "$WORK/openssl.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
[dn]
CN = $CN
[v3]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

echo "1/4  Generating a code-signing certificate..."
openssl req -x509 -newkey rsa:2048 \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
    -days 3650 -nodes \
    -config "$WORK/openssl.cnf" -extensions v3 >/dev/null 2>&1

# OpenSSL 3 defaults to an AES/SHA256 PKCS#12 that macOS Security rejects with
# "MAC verification failed during PKCS12 import (wrong password?)". -legacy picks
# the 3DES/SHA1 encoding it accepts.
P12_PASS="finderai-transport"
openssl pkcs12 -export -legacy -macalg sha1 \
    -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -out "$WORK/cert.p12" -passout "pass:$P12_PASS" -name "$CN" >/dev/null 2>&1

echo "2/4  Importing the identity into your login keychain..."
security import "$WORK/cert.p12" -k "$LOGIN_KEYCHAIN" -P "$P12_PASS" \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null

echo "3/4  Trusting it for code signing only..."
echo "     macOS asks for your password or Touch ID to change the trust settings."
security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$WORK/cert.pem"

echo "4/4  Authorising codesign to use the key..."
echo "     A dialog appears: \"codesign wants to sign using key '$CN'\"."
echo "     Enter your Mac login password and press \"Always Allow\"."
if ! probe_signing; then
    echo >&2
    echo "codesign could not use the key (the dialog was denied or closed)." >&2
    echo "The identity is installed; run scripts/ensure-signing-identity.sh to be" >&2
    echo "asked again, or scripts/remove-signing-identity.sh to undo it." >&2
    exit 1
fi
# "Allow" lets that one signature through and asks again next time. Sign once
# more so a second dialog shows up here, while the reason is still on screen.
echo "     Checking that it will not ask again (press \"Always Allow\" if it does)..."
if ! probe_signing; then
    echo "codesign was let through once but not the second time." >&2
    echo "Run scripts/ensure-signing-identity.sh and press \"Always Allow\"." >&2
    exit 1
fi

echo
echo "Done. '$CN' is ready in your login keychain."
echo
echo "    ./scripts/build-workspace-app.sh"
echo "    ./scripts/install-workspace-app.sh"
echo
echo "macOS will ask for folder access once more (the identity changed),"
echo "then remember it across future rebuilds."
