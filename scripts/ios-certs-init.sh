#!/usr/bin/env bash
# ONE-TIME per app: creates (or reuses) the App Store distribution certificate and
# the app's provisioning profile, encrypted in the ios-certificates repo.
# Run in YOUR account from the mobile-ci folder. Uses your own git login for the repo.
# Usage: bash scripts/ios-certs-init.sh com.aratavan.<appname>
set -euo pipefail

bundle_id="${1:?Usage: ios-certs-init.sh com.aratavan.<appname>}"
dir="$HOME/.aratavan-ci"
# shellcheck disable=SC1091
source "$dir/shared.env"

cd "$(dirname "$0")/.."
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
export BUNDLE_ID="$bundle_id" APPLE_TEAM_ID ASC_KEY_ID ASC_ISSUER_ID MATCH_GIT_URL MATCH_PASSWORD
ASC_KEY_P8_BASE64="$(base64 < "$ASC_KEY_P8_FILE" | tr -d '\n')"
export ASC_KEY_P8_BASE64

fastlane ios certs_init
