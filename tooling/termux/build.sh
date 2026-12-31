#!/usr/bin/env bash
set -euo pipefail

cd /storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go
. ./tooling/env.sh
export RUNTIME_INPUT_STORE_URL="${RUNTIME_INPUT_STORE_URL:-}"
bash ./runtime/build-runtime.sh arm64-v8a
bash ./tooling/build-apk.sh --no-companion
