#!/bin/sh
# Makes the page's files, as molt serves them: ui/build.sh [FOLDER]
# Needs wasm-ld, which comes with LLD. BLOOD_WASM_LD can name another one.
set -eu
cd "$(dirname "$0")/.."
out="${1:-ui/dist}"
mkdir -p "$out"
blood build molt.ui.bw_call -o "$out/page.wasm" --emit cdylib --target wasm32-unknown-unknown --opt z --lto full
cp ui/page.css ui/icon.svg ui/dither.svg ui/font-text.woff2 ui/font-mono.woff2 ui/font-license.txt "$out"
# molt sends these to browsers that accept them, which are all of them.
gzip -9kf "$out/page.wasm" "$out/page.css"
chmod 644 "$out"/*
