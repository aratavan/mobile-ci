#!/usr/bin/env bash
# Prepares the macOS account that hosts the GitHub runner (recommended: a separate
# standard user such as "cibuild"). Safe to run more than once.
#
# Before running, in your ADMIN account:
#   1. Install Xcode 26+ from the App Store, then:
#        sudo xcode-select -s /Applications/Xcode.app
#        sudo xcodebuild -license accept
#        sudo xcodebuild -runFirstLaunch
#   2. brew install fastlane cocoapods gh openjdk@17
#      brew install --cask android-commandlinetools
#
# Usage (in the runner account):  bash setup-mac.sh [path-to-actions-runner-folder]
set -euo pipefail

RUNNER_DIR="${1:-$HOME/actions-runner}"
FLUTTER_DIR="$HOME/development/flutter"
SDK="$HOME/Library/Android/sdk"
BREW_PREFIX="$(brew --prefix 2>/dev/null || echo /usr/local)"  # /usr/local on Intel, /opt/homebrew on Apple Silicon
# Prefer a system-registered JDK 17 (e.g. Zulu), else Homebrew's openjdk@17.
JAVA_HOME="$(/usr/libexec/java_home -v 17 2>/dev/null || echo "$BREW_PREFIX/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home")"
export JAVA_HOME

ok()   { echo "OK    $*"; }
fail() { echo "STOP  $*"; exit 1; }

echo "== Checking this Mac =="
[[ "$(uname -m)" == "x86_64" ]] && ok "Intel Mac" || ok "Apple Silicon Mac"
ok "macOS $(sw_vers -productVersion)"

xcode-select -p >/dev/null 2>&1 || fail "Xcode not found. Install it in the admin account (see top of this script)."
xcode_version="$(xcodebuild -version | awk 'NR==1 {print $2}')"
(( ${xcode_version%%.*} >= 26 )) || fail "Xcode $xcode_version is too old. App Store Connect needs Xcode 26 or later."
ok "Xcode $xcode_version"

for tool in fastlane pod gh sdkmanager; do
  command -v "$tool" >/dev/null 2>&1 || fail "'$tool' missing. In the admin account run: brew install fastlane cocoapods gh openjdk@17 && brew install --cask android-commandlinetools"
done
[[ -x "$JAVA_HOME/bin/java" ]] || fail "Java 17 not found at $JAVA_HOME. In the admin account run: brew install openjdk@17"
ok "fastlane, CocoaPods, gh, Android command-line tools, Java 17"

echo "== Flutter =="
if [[ ! -x "$FLUTTER_DIR/bin/flutter" ]]; then
  mkdir -p "$(dirname "$FLUTTER_DIR")"
  git clone https://github.com/flutter/flutter.git -b stable "$FLUTTER_DIR"
fi
export PATH="$FLUTTER_DIR/bin:$SDK/platform-tools:$JAVA_HOME/bin:$PATH"
flutter config --no-analytics >/dev/null
ok "Flutter at $FLUTTER_DIR"

echo "== Android SDK =="
mkdir -p "$SDK"
{ yes || true; } | sdkmanager --sdk_root="$SDK" "platform-tools" "cmdline-tools;latest" "platforms;android-36" "build-tools;36.0.0" >/dev/null  # flutter doctor needs a platform; 36 = Flutter's default compileSdk
{ yes || true; } | sdkmanager --sdk_root="$SDK" --licenses >/dev/null
flutter config --android-sdk "$SDK" --jdk-dir "$JAVA_HOME" >/dev/null
ok "Android SDK at $SDK"

flutter precache --ios --android >/dev/null
flutter doctor -v || true

echo "== Shell profile for this account =="
PROFILE_LINE="export PATH=\"$FLUTTER_DIR/bin:$SDK/platform-tools:$JAVA_HOME/bin:\$PATH\"; export JAVA_HOME=\"$JAVA_HOME\"; export ANDROID_HOME=\"$SDK\""
grep -qF "$FLUTTER_DIR/bin" "$HOME/.zprofile" 2>/dev/null || echo "$PROFILE_LINE" >> "$HOME/.zprofile"
ok "~/.zprofile updated"

echo "== GitHub runner environment =="
if [[ -d "$RUNNER_DIR" ]]; then
  cat > "$RUNNER_DIR/.env" <<EOF
LANG=en_US.UTF-8
LC_ALL=en_US.UTF-8
JAVA_HOME=$JAVA_HOME
ANDROID_HOME=$SDK
ANDROID_SDK_ROOT=$SDK
EOF
  echo "$FLUTTER_DIR/bin:$SDK/platform-tools:$JAVA_HOME/bin:$BREW_PREFIX/bin:/usr/bin:/bin:/usr/sbin:/sbin" > "$RUNNER_DIR/.path"
  ok "Wrote $RUNNER_DIR/.env and .path. Restart the runner: cd $RUNNER_DIR && ./svc.sh stop && ./svc.sh start"
else
  echo "NOTE  No runner folder at $RUNNER_DIR yet. Register the runner (README step 4), then run this script again."
fi

echo "Done."
