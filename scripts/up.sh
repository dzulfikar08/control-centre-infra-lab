#!/usr/bin/env bash
# Bring the whole lab up (called by `make up` after tools + cluster).
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/install-manual.sh
