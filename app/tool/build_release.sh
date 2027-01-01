#!/usr/bin/env bash
# Ascend release build script.
#   * Dart obfuscation            --obfuscate
#   * Split debug symbols         --split-debug-info=build/symbols/<version>/<target>
#   * Config + pins via           --dart-define-from-file=env/prod.json
#
# Usage (from the app/ folder):
#   ENV_FILE=env/prod.json ./tool/build_release.sh android
#   ENV_FILE=env/prod.json ./tool/build_release.sh ios      (macOS only)
#   ENV_FILE=env/prod.json ./tool/build_release.sh all
#
# Keep build/symbols/** private. Upload the tarball to your crash reporting
# tool to de-obfuscate stack traces. Never ship symbols inside the app.
set -euo pipefail
cd "$(dirname "$0")/.."

ENV_FILE="${ENV_FILE:-env/prod.json}"
TARGET="${1:-all}"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Missing $ENV_FILE. Copy env/prod.example.json and fill it in." >&2
  exit 1
fi
if grep -q 'BASE64_SHA256_PIN' "$ENV_FILE"; then
  echo "Replace the placeholder API_CERT_PINS in $ENV_FILE with real pins first." >&2
  exit 1
fi

APP_VERSION="$(grep '^version:' pubspec.yaml | awk '{print $2}' | tr '+' '-')"
SYMBOLS_ROOT="build/symbols/${APP_VERSION}"
DEFINES="--dart-define-from-file=${ENV_FILE}"

flutter pub get

build_android() {
  local out="${SYMBOLS_ROOT}/android"
  mkdir -p "$out"
  flutter build apk --release --obfuscate --split-debug-info="$out/apk" $DEFINES
  flutter build appbundle --release --obfuscate --split-debug-info="$out/aab" $DEFINES
}

build_ios() {
  local out="${SYMBOLS_ROOT}/ios"
  mkdir -p "$out"
  flutter build ipa --release --obfuscate --split-debug-info="$out" $DEFINES
}

case "$TARGET" in
  android) build_android ;;
  ios) build_ios ;;
  all)
    build_android
    if [[ "$(uname -s)" == "Darwin" ]]; then
      build_ios
    else
      echo "Skipping iOS build: run 'tool/build_release.sh ios' on macOS." >&2
    fi
    ;;
  *)
    echo "Usage: ENV_FILE=env/prod.json $0 [android|ios|all]" >&2
    exit 2
    ;;
esac

# Archive symbols per version. Store them in your private build artifact store.
if command -v tar >/dev/null 2>&1; then
  tar -czf "build/symbols/ascend-${APP_VERSION}-symbols.tar.gz" -C "$SYMBOLS_ROOT" .
  echo "Symbols archived: build/symbols/ascend-${APP_VERSION}-symbols.tar.gz"
fi
echo "Done. Archive the symbols file and upload it to crash reporting."
