#!/bin/sh
# Downloads the pinned Blood compiler, checks it, and unpacks it into a folder (default:
# .toolchain/<version>). When changing the version, also change `toolchain` in package.blood and run
# `blood pkg update`. The checksums are on the release's page.
set -eu

version=0.0.30
case "$(uname -s)/$(uname -m)" in
  Darwin/arm64) target=macos-arm64 sha256=302e8fa1c7cdf15822870f8c4577eb7fd1f4796f06beedba6f545f2ac55007ed ;;
  Linux/x86_64) target=linux-x86_64 sha256=634709a5df3dcea0b6922ad6d48c426cfe92987f1457c4a13e678ab4915cf1ab ;;
  Linux/aarch64) target=linux-arm64 sha256=db755c912a1de54152ba1cb7bebcc0cf7266356416df4f29e650df3bae96a387 ;;
  *) echo "no Blood $version for this machine" >&2; exit 1 ;;
esac

dest="${1:-$(cd "$(dirname "$0")/.." && pwd)/.toolchain/$version}"
[ ! -e "$dest" ] || { echo "$dest exists already" >&2; exit 1; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL --retry 3 -o "$tmp/blood.tar.gz" \
  "https://github.com/anomalyco/blood/releases/download/v$version/blood-$version-$target.tar.gz"
if command -v sha256sum >/dev/null; then sum="sha256sum"; else sum="shasum -a 256"; fi
echo "$sha256  $tmp/blood.tar.gz" | $sum -c - >&2
mkdir -p "$dest"
tar -xzf "$tmp/blood.tar.gz" -C "$dest"
echo "$dest/blood"
