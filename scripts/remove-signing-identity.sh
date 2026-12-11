#!/bin/sh
# Removes the local code-signing identity created by create-signing-identity.sh:
# the trust setting and the key and certificate in the login keychain.
#
# Also retires the dedicated keychain (finderai-signing) that an earlier version
# of create-signing-identity.sh kept the identity in, and its search-list entry.
#
# After this the identity is gone. The next local build creates a fresh one
# (build-workspace-app.sh calls ensure-signing-identity.sh), and macOS re-asks
# for folder access once because the certificate is new.

set -eu

CN="FinderAI Local Signing"
LOGIN_KEYCHAIN=$(security login-keychain 2>/dev/null |
    sed -n 's/^[[:space:]]*"\(.*\)"[[:space:]]*$/\1/p' | head -1)
[ -n "$LOGIN_KEYCHAIN" ] || LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
LEGACY_KEYCHAIN_NAME="finderai-signing.keychain"
LEGACY_KEYCHAIN="$HOME/Library/Keychains/${LEGACY_KEYCHAIN_NAME}-db"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/finderai-unsign.XXXXXX")
trap 'rm -rf "$WORK"' EXIT HUP INT TERM

removed_any=0

# Trust settings live in the user's trust store regardless of which keychain
# holds the certificate, so they are removed by certificate, not by keychain.
# There can be two certificates of this name while the dedicated keychain is
# being retired; each gets its own file.
security find-certificate -a -c "$CN" -p 2>/dev/null |
    awk -v dir="$WORK" '
        /-----BEGIN CERTIFICATE-----/ { n++ }
        n { print > (dir "/cert-" n ".pem") }
    '
for cert in "$WORK"/cert-*.pem; do
    [ -f "$cert" ] || continue
    echo "Removing the code-signing trust setting..."
    security remove-trusted-cert "$cert" 2>/dev/null || \
        echo "  (no trust setting found; continuing)"
    removed_any=1
done

if [ -f "$LEGACY_KEYCHAIN" ]; then
    echo "Removing the dedicated keychain of the earlier design..."
    # By full path: name resolution goes through the search list, and a
    # keychain that fell out of the list would silently survive. It needs no
    # unlocking, which matters because this keychain may refuse its password.
    security delete-keychain "$LEGACY_KEYCHAIN" 2>/dev/null || rm -f "$LEGACY_KEYCHAIN"
    removed_any=1
fi

# delete-keychain drops the search-list entry too. An entry can still be left
# behind (the file was removed some other way), and a dangling entry makes
# every keychain search stumble. Rebuild the list without it, one entry per
# line: a sed|xargs pipeline once flattened the list and wrote a corrupt entry
# like '"login.keychain-db -db"'.
if security list-keychains -d user | grep -qF "$LEGACY_KEYCHAIN_NAME"; then
    security list-keychains -d user |
        sed 's/^[[:space:]]*"//; s/"[[:space:]]*$//' |
        grep -vF "$LEGACY_KEYCHAIN_NAME" > "$WORK/search-list" || true
    if [ -s "$WORK/search-list" ]; then
        (
            set -f
            IFS='
'
            # shellcheck disable=SC2046
            security list-keychains -d user -s $(cat "$WORK/search-list")
        )
    fi
fi

# Not `find-identity -v`: the trust setting is already gone by now, so the
# identity no longer counts as valid and -v would skip the one to delete.
if security find-identity -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null | grep -qF "\"$CN\""; then
    echo "Removing the identity from your login keychain..."
    security delete-identity -c "$CN" "$LOGIN_KEYCHAIN" >/dev/null
    removed_any=1
fi

echo
if [ "$removed_any" -eq 1 ]; then
    echo "Removed. The next local build creates a fresh identity."
else
    echo "Nothing to remove."
fi
