#!/bin/bash
# certificate.sh: makes a certificate to sign the Mac app with, called "MacFrames", in this user's keychain.
# Once is enough. macOS ties an app's permissions to who signed it, so with this they stay after an update.
# Without it build.sh signs for the exact build only. It's not one of Apple's, so a download is still
# stopped the first time. Nothing on the Mac is set to trust it, and its key can't be taken out again.
set -euo pipefail
if security find-identity -p codesigning | grep -q '"MacFrames"'; then echo "There is one already."; exit; fi
umask 077
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cat > "$work/conf" <<CONF
[req]
distinguished_name = name
x509_extensions = use
prompt = no
[name]
CN = MacFrames
[use]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CONF
openssl=/usr/bin/openssl
$openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 7300 -config "$work/conf" -keyout "$work/key" -out "$work/cert" 2>/dev/null
P12=$(uuidgen) && export P12
$openssl pkcs12 -export -name MacFrames -in "$work/cert" -inkey "$work/key" -out "$work/both.p12" -passout env:P12
security import "$work/both.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$P12" -x -T /usr/bin/codesign
echo "Made. The first time it's used, macOS asks whether codesign may: Always Allow."
