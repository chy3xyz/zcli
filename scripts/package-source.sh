#!/usr/bin/env bash
# Build the immutable source tarball shipped as a GitHub Release asset.
# Usage: scripts/package-source.sh [tag-or-ref] [outdir]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

ref="${1:-HEAD}"
outdir="${2:-dist}"
version="$(sed -n 's/.*"\([0-9][^"]*\)".*/\1/p' build.zig.zon | head -1)"
if [[ -z "$version" ]]; then
  echo "error: could not read .version from build.zig.zon" >&2
  exit 1
fi

mkdir -p "$outdir"
asset="$outdir/zcli-v${version}.tar.gz"
git archive --format=tar.gz --prefix="zcli-${version}/" -o "$asset" "$ref"
sha256sum "$asset" | tee "$outdir/SHA256SUMS"
echo "wrote $asset"
