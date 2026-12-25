#!/bin/bash
# Builds agent.so for the RC 2, which runs 32-bit Android 11. Needs NDK r27; set ANDROID_NDK_HOME to it.
set -euo pipefail
cd "$(dirname "$0")"
"$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin/armv7a-linux-androideabi30-clang \
    -shared -fPIC -Os -s -Wall -Wextra -Wl,--build-id=none -o agent.so agent.c -llog
ls -l agent.so
