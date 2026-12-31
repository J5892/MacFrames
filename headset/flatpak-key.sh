#!/bin/bash
# headset/flatpak-key.sh steamos@ADDRESS: makes the key that signs the Flatpak, once. The secret half goes in a
# file only you can read on this Mac; keep a copy somewhere safe, since a headset takes updates from this key
# only. The public half is headset/flatpak-key.asc, for everyone. The headset's gpg makes it, in memory.
set -euo pipefail
cd "$(dirname "$0")"
headset=${1:?steamos@ADDRESS}
secret="$HOME/Library/Application Support/MacFrames Release/flatpak-key.secret.asc"
[ ! -e "$secret" ] || { echo "There's a key already: $secret"; exit 1; }
umask 077
mkdir -p "$(dirname "$secret")"
ssh "$headset" 'set -e; umask 077; export GNUPGHOME=$(mktemp -d "$XDG_RUNTIME_DIR/macframes-key.XXXXXXXX")
    trap "gpgconf --kill all; rm -rf \"$GNUPGHOME\"" EXIT
    gpg --batch --quiet --passphrase "" --quick-generate-key "MacFrames Flatpak" rsa4096 sign never 2>/dev/null
    gpg --batch --armor --export-secret-keys; echo ---; gpg --batch --armor --export' > "$secret.new"
sed '/^---$/,$d' "$secret.new" > "$secret"
sed '1,/^---$/d' "$secret.new" > flatpak-key.asc
rm "$secret.new"; chmod 644 flatpak-key.asc
grep -q "BEGIN PGP PRIVATE KEY" "$secret" && grep -q "BEGIN PGP PUBLIC KEY" flatpak-key.asc
echo "Made. The secret half: $secret"
