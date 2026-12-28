#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p artifacts
sources=()
for file in Sources/AgentLiveWallpaper/*.swift; do
  if [[ "$file" != */main.swift ]]; then sources+=("$file"); fi
done
swiftc -module-cache-path "$PWD/.build/local-module-cache" "${sources[@]}" scripts/test-layered.swift -o artifacts/test-layered
artifacts/test-layered "$@"
