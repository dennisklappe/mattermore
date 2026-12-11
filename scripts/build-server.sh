#!/usr/bin/env bash
#
# Builds the Mattermore server binary.
#
# Usage: ./scripts/build-server.sh [output-path]
#        EXTRA_PATCHES_DIR=<dir> applies <dir>/*.patch after patches/server/.
# Requires: git, go, node, npm.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$(readlink -f "${1:-$ROOT/dist/mattermore-server}")"
WORK="$ROOT/build/server"

# shellcheck source=../upstream.env
source "$ROOT/upstream.env"

echo "==> upstream $SERVER_TAG"
rm -rf "$WORK"; mkdir -p "$(dirname "$WORK")" "$(dirname "$OUT")"
git clone --quiet --depth 1 --branch "$SERVER_TAG" \
    https://github.com/mattermost/mattermost.git "$WORK"

for patch in "$ROOT"/patches/server/*.patch; do
    echo "    $(basename "$patch")"
    git -C "$WORK" apply "$patch"
done

# Patches kept outside this repository apply last, in name order. Unset by
# default, so a plain build is unchanged.
if [ -n "${EXTRA_PATCHES_DIR:-}" ]; then
    for patch in "$EXTRA_PATCHES_DIR"/*.patch; do
        [ -e "$patch" ] || continue
        echo "    $(basename "$patch") (extra)"
        git -C "$WORK" apply "$patch"
    done
fi

# The marks are images, not code, so they are copied rather than patched. They
# are committed already rendered, so this needs no image tooling.
"$ROOT/scripts/brand-assets.sh" apply "$WORK"

# Upstream's own build does this and gitignores the result: the server module
# depends on server/public, and without a workspace Go resolves it to the
# published version, which lags the tree and fails to compile.
( cd "$WORK/server" && go work init . ./public )

( cd "$WORK/server" && go build -o "$OUT" ./cmd/mattermost )

# Two patches change only the web app, and the official image ships a prebuilt
# one. Without this step those patches are inert: the guest administration
# screens stay hidden and the licence badges stay put. Roughly four minutes.
if [ "${SKIP_WEBAPP:-}" != "1" ]; then
    echo "==> building the web app"
    # v12.2.0 shipped a package-lock.json that disagrees with its package.json
    # (react-is), which makes npm ci refuse. Fall back to a normal install so a
    # lockfile slip upstream does not block the build.
    ( cd "$WORK/webapp" && { npm ci --no-audit --no-fund --engine-strict=false \
        || { echo "==> npm ci failed, lockfile out of sync upstream, using npm install"; \
             npm install --no-audit --no-fund --engine-strict=false; }; } )
    ( cd "$WORK/webapp" && NODE_OPTIONS=--max-old-space-size=6144 npm run build )
    rm -rf "$(dirname "$OUT")/client"
    cp -r "$WORK/webapp/channels/dist" "$(dirname "$OUT")/client"
    echo "==> $(dirname "$OUT")/client"
fi

echo "==> $OUT"
