#!/usr/bin/env bash
set -euo pipefail

cd /storage/emulated/0/AppProjects1/.ZeroAicy/Agent/dsh-Go
. ./tooling/env.sh
bash ./tooling/build-apk.sh --no-companion
