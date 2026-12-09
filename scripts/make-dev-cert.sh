#!/bin/zsh
# Makes a self-signed "Discothece Development" code-signing certificate in your login Keychain.
# scripts/bundle.sh then signs every build with it, so macOS keeps the app's audio permission and
# Keychain access across rebuilds. Local only: it signs nothing but your own builds and is never
# needed for releases. Remove it any time in Keychain Access (login → My Certificates).
set -euo pipefail
name="Discothece Development"
if security find-certificate -c "$name" >/dev/null 2>&1; then
  echo "\"$name\" already exists."; exit 0
fi
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cat > $dir/ext.cnf <<CNF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CNF
# macOS's own LibreSSL writes a PKCS#12 file the Keychain can import (OpenSSL 3 needs -legacy).
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -keyout $dir/key.pem -out $dir/cert.pem -days 3650 -config $dir/ext.cnf 2>/dev/null
pass=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl pkcs12 -export -inkey $dir/key.pem -in $dir/cert.pem -name "$name" -out $dir/id.p12 -passout pass:$pass
security import $dir/id.p12 -k ~/Library/Keychains/login.keychain-db -P "$pass" -T /usr/bin/codesign
echo "Created \"$name\". Rebuild with scripts/bundle.sh."
