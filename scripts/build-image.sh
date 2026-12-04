#!/usr/bin/env bash
#
# Builds the Mattermore server image: upstream's Team Edition image with our
# binary and our calls, agents and playbooks plugins.
#
# Usage: ./scripts/build-image.sh [tag]
# Requires: podman or docker, plus whatever build-server.sh, build-calls.sh, build-agents.sh and
# build-playbooks.sh need.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TAG="${1:-mattermore:dev}"
STAGE="$ROOT/build/image"

# shellcheck source=../upstream.env
source "$ROOT/upstream.env"

# CI sets CONTAINER_ENGINE=docker, because the runners ship podman too and the
# image has to land in the store the push step reads from.
engine="${CONTAINER_ENGINE:-$(command -v podman || command -v docker)}" || {
    echo "needs podman or docker" >&2; exit 1
}
command -v "$engine" >/dev/null || { echo "no such engine: $engine" >&2; exit 1; }

rm -rf "$STAGE"; mkdir -p "$STAGE"
"$ROOT/scripts/build-server.sh" "$STAGE/mattermore-server"   # also emits $STAGE/client
"$ROOT/scripts/build-calls.sh" "$STAGE"
mv "$STAGE/mattermore-calls-$CALLS_VERSION.tar.gz" "$STAGE/mattermore-calls.tar.gz"
"$ROOT/scripts/build-agents.sh" "$STAGE"
mv "$STAGE/mattermore-agents-$AGENTS_VERSION.tar.gz" "$STAGE/mattermore-agents.tar.gz"
"$ROOT/scripts/build-playbooks.sh" "$STAGE"
mv "$STAGE/mattermore-playbooks-$PLAYBOOKS_VERSION.tar.gz" "$STAGE/mattermore-playbooks.tar.gz"
# The checksums are for people downloading the bundles, not for the image.
rm -f "$STAGE"/mattermore-calls-*.sha256 "$STAGE"/mattermore-agents-*.sha256 "$STAGE"/mattermore-playbooks-*.sha256
cp "$ROOT/Containerfile" "$STAGE/Containerfile"

# The image rewrites the config upstream ships, so both halves of that go into
# the build context.
mkdir -p "$STAGE/config" "$STAGE/scripts"
cp "$ROOT/config/overrides.json" "$STAGE/config/overrides.json"
cp "$ROOT/scripts/merge-config.py" "$STAGE/scripts/merge-config.py"

"$engine" build --build-arg "UPSTREAM_VERSION=${SERVER_TAG#v}" \
    ${SOURCE_URL:+--build-arg "SOURCE_URL=$SOURCE_URL"} \
    -t "$TAG" -f "$STAGE/Containerfile" "$STAGE"
echo "==> $TAG"
