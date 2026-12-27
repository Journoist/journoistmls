#!/usr/bin/env bash
# Runs the pure-Dart test suite. On Linux, the OpenMLS native library is
# downloaded by the openmls build hook during the first test compile. The Dart
# test runner may then fail to find the library by name, so the hook cache
# directory is added to LD_LIBRARY_PATH before running the suite.
set -euo pipefail

cd "$(dirname "$0")/.."

dart pub get

lib="$(find .dart_tool/hooks_runner/shared/openmls/build -name libopenmls_frb.so -print -quit 2>/dev/null || true)"
if [ -z "$lib" ]; then
  # First test compile triggers the openmls build hook and its verified
  # native-library download. This test does not load the native library.
  dart test test/protocol_engine_test.dart >/dev/null 2>&1 || true
  lib="$(find .dart_tool/hooks_runner/shared/openmls/build -name libopenmls_frb.so -print -quit 2>/dev/null || true)"
fi
if [ -n "$lib" ]; then
  export LD_LIBRARY_PATH="$(dirname "$lib")${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi

dart test "$@"
