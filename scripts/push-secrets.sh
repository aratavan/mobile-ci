#!/usr/bin/env bash
# Pushes every secret the release workflow needs into ONE app repo.
# (GitHub Free organizations cannot share org-level secrets with private repos,
#  so each repo gets its own copy. Re-run this to rotate a value everywhere.)
#
# Needs: gh auth login (as an org admin), ~/.aratavan-ci/shared.env,
#        ~/.aratavan-ci/keystores/<appname>.jks + .properties (new-android-keystore.sh)
# Usage: bash push-secrets.sh <repo-name> <appname> [--ios-only]
set -euo pipefail

ORG="${ORG:-aratavan}"
repo="${1:?Usage: push-secrets.sh <repo-name> <appname> [--ios-only]}"
app="${2:?Usage: push-secrets.sh <repo-name> <appname> [--ios-only]}"
ios_only="${3:-}"
dir="$HOME/.aratavan-ci"
target="$ORG/$repo"

[[ -f "$dir/shared.env" ]] || { echo "STOP  $dir/shared.env not found (copy scripts/shared.env.example)"; exit 1; }
# shellcheck disable=SC1091
source "$dir/shared.env"

put() {  # name, value  (value goes through stdin, never on the command line)
  printf '%s' "$2" | gh secret set "$1" --repo "$target" >/dev/null
  echo "  set $1"
}
b64() { base64 < "$1" | tr -d '\n'; }

echo "Pushing secrets to $target"

put APPLE_TEAM_ID "$APPLE_TEAM_ID"
put ASC_KEY_ID "$ASC_KEY_ID"
put ASC_ISSUER_ID "$ASC_ISSUER_ID"
put ASC_KEY_P8_BASE64 "$(b64 "$ASC_KEY_P8_FILE")"
put MATCH_GIT_URL "$MATCH_GIT_URL"
put MATCH_PASSWORD "$MATCH_PASSWORD"
put MATCH_GIT_BASIC_AUTHORIZATION "$(printf '%s:%s' "$MATCH_GIT_USER" "$MATCH_GIT_TOKEN" | base64 | tr -d '\n')"
put CI_KEYCHAIN_PASSWORD "$CI_KEYCHAIN_PASSWORD"

if [[ "$ios_only" != "--ios-only" ]]; then
  ks="$dir/keystores/$app.jks"
  props="$dir/keystores/$app.properties"
  [[ -f "$ks" && -f "$props" ]] || { echo "STOP  No keystore for '$app'. Run new-android-keystore.sh $app first."; exit 1; }
  # shellcheck disable=SC1090
  source "$props"
  put PLAY_JSON_KEY "$(cat "$PLAY_JSON_KEY_FILE")"
  put ANDROID_KEYSTORE_BASE64 "$(b64 "$ks")"
  put ANDROID_KEYSTORE_PASSWORD "$STORE_PASSWORD"
  put ANDROID_KEY_ALIAS "$KEY_ALIAS"
  put ANDROID_KEY_PASSWORD "$KEY_PASSWORD"
fi

echo "Done."
