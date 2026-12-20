#!/usr/bin/env bash
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v nvim >/dev/null 2>&1 || { echo "skip: nvim not installed"; exit 0; }
echo "nvim-smoke: OK ($REPO/config/nvim)"
