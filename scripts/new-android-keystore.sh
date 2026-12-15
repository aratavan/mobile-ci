#!/usr/bin/env bash
# Creates the Android UPLOAD key for one app (Play App Signing holds the real signing key).
# Run in YOUR account, not the runner account.
# Usage: bash new-android-keystore.sh <appname>
#   -> ~/.aratavan-ci/keystores/<appname>.jks
#   -> ~/.aratavan-ci/keystores/<appname>.properties (passwords; used by push-secrets.sh)
set -euo pipefail

app="${1:?Usage: new-android-keystore.sh <appname>}"
dir="$HOME/.aratavan-ci/keystores"
ks="$dir/$app.jks"
props="$dir/$app.properties"

mkdir -p "$dir"
chmod 700 "$HOME/.aratavan-ci" "$dir"
[[ -e "$ks" ]] && { echo "STOP  $ks already exists. Never replace an upload key that Play already knows."; exit 1; }

# PKCS12 keystores use the same password for the store and the key.
password="$(openssl rand -base64 30 | tr -d '/+=\n' | cut -c1-32)"

keytool -genkeypair -v \
  -keystore "$ks" -storetype PKCS12 \
  -alias upload -keyalg RSA -keysize 2048 -validity 10000 \
  -storepass "$password" -keypass "$password" \
  -dname "CN=Aratavan, O=Aratavan, C=IN" >/dev/null

cat > "$props" <<EOF
KEY_ALIAS=upload
STORE_PASSWORD=$password
KEY_PASSWORD=$password
EOF
chmod 600 "$ks" "$props"

echo "Created $ks"
echo "Back up ~/.aratavan-ci to an encrypted drive or password manager now."
