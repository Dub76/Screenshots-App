#!/bin/zsh
# Creates the self-signed code signing certificate "Screenshots Signing" (valid 10 years) in the login keychain,
# plus a password-protected backup (.p12). Run once per developer Mac; build.sh then signs with it.
# Every build signed with the same certificate keeps the macOS permissions (Screen Recording, Accessibility).
# If the certificate is lost, users have to grant those permissions again: keep the backup safe.
set -euo pipefail
NAME="Screenshots Signing"
OUT="${1:-$HOME/Documents/Screenshots-Signing}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning | grep -qF "\"$NAME\""; then
  echo "Das Zertifikat „$NAME“ ist schon im Schlüsselbund, nichts zu tun."
  exit 0
fi
if [[ -e "$OUT/$NAME.p12" ]]; then
  echo "$OUT/$NAME.p12 gibt es schon, aber nicht im Schlüsselbund. Zum Wiederherstellen doppelklicken (Passwort aus dem Schlüsselbund-Eintrag „$NAME p12“ oder dem Passwort-Manager)." >&2
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/cert.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF
# macOS's own openssl (LibreSSL) writes a .p12 that the keychain can import; Homebrew's OpenSSL 3 would need -legacy.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cnf" \
  -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
export P12PASS=$(/usr/bin/openssl rand -base64 24)
mkdir -p "$OUT"
chmod 700 "$OUT"
/usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$NAME" \
  -passout env:P12PASS -out "$OUT/$NAME.p12"
chmod 600 "$OUT/$NAME.p12"
cp "$tmp/cert.pem" "$OUT/$NAME.cer.pem"

# shortcut: security takes passwords only as arguments, so they show briefly in the process list; fine on a personal Mac.
security add-generic-password -a "$USER" -s "$NAME p12" -l "$NAME p12" -w "$P12PASS" -U "$KEYCHAIN"
security import "$OUT/$NAME.p12" -k "$KEYCHAIN" -P "$P12PASS" -T /usr/bin/codesign
# Trust it for code signing only (macOS asks for the login password), so find-identity -v and build.sh see it.
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$tmp/cert.pem"

security find-identity -v -p codesigning | grep -F "\"$NAME\""
echo "Fertig. Sicherung: $OUT/$NAME.p12, Passwort im Schlüsselbund unter „$NAME p12“."
echo "Beides zusätzlich in den Passwort-Manager legen."
