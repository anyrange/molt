#!/bin/sh
# Makes the page's files, as molt serves them: src/ui/build.sh [FOLDER]
# Needs wasm-ld, which comes with LLD. BLOOD_WASM_LD can name another one.
set -eu
cd "$(dirname "$0")/../.."
out="${1:-src/ui/dist}"
mkdir -p "$out"
blood build molt.ui.bw_call -o "$out/page.wasm" --emit cdylib --target wasm32-unknown-unknown --opt z --lto full
for file in page.css icon.svg font-text.woff2 font-mono.woff2 font-license.txt; do cp "src/ui/$file" "$out"; done
# molt sends these to browsers that accept them, which are all of them.
gzip -9kf "$out/page.wasm" "$out/page.css"
chmod 644 "$out"/*
