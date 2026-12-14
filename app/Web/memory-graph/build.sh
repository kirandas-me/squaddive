#!/bin/zsh
# Rebuilds app/Resources/MemoryGraph/graph.js from main.js. Only needed after editing main.js or bumping a library.
set -euo pipefail
cd "${0:A:h}"
[[ -d node_modules ]] || npm install --silent
npx esbuild main.js --bundle --minify --format=iife --target=safari16 --outfile=../../Resources/MemoryGraph/graph.js
cp index.html ../../Resources/MemoryGraph/index.html
echo "Built Resources/MemoryGraph"
