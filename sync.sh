#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "$0")"
git pull --ff-only origin main
./build.sh
