#!/usr/bin/env bash
#
# Builds the Mattermore Agents plugin bundle.
#
# Usage: ./scripts/build-agents.sh [output-dir]
# Requires: git, go, node, npm, make.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$ROOT/dist}"
WORK="$ROOT/build/agents"

# shellcheck source=../upstream.env
source "$ROOT/upstream.env"

echo "==> upstream $AGENTS_TAG, mattermore $AGENTS_VERSION"
rm -rf "$WORK"; mkdir -p "$(dirname "$WORK")" "$OUT"
git clone --quiet --depth 1 --branch "$AGENTS_TAG" \
    https://github.com/mattermost/mattermost-plugin-agents.git "$WORK"

for patch in "$ROOT"/patches/agents/*.patch; do
    echo "    $(basename "$patch")"
    git -C "$WORK" apply "$patch"
done

# A fresh checkout does not compile until the manifest is generated.
make -C "$WORK" apply

# The Source Available enterprise package must not be in the binary. A bundle
# that carried it would redistribute code Mattermore does not ship.
if (cd "$WORK" && go list -deps ./server/) | grep -q 'mattermost-plugin-agents/v2/enterprise'; then
    echo "the Source Available enterprise package is still compiled in" >&2
    exit 1
fi

# The plugin pins its Node version in .nvmrc, and a newer npm can reject the
# plugin's lockfile. The Calls 2 webapp in the same image needs Node 24.18 or
# newer, so the image build cannot satisfy both exactly. Enforce the same major
# and warn on the rest: a breaking npm difference shows up as npm ci failing
# here, which is still before anything is shipped.
want="$(tr -d '[:space:]v' < "$WORK/.nvmrc")"
have="$(node -v | tr -d 'v')"
case "$have" in
    "$want"|"$want".*) ;;
    "${want%%.*}".*) echo "warning: the plugin pins Node $want (.nvmrc) and this is Node $have; same major, continuing" >&2 ;;
    *) echo "the plugin wants Node $want (.nvmrc) but this is Node $have" >&2; exit 1 ;;
esac

# The webapp is installed up front for the same reason the calls build does it.
( cd "$WORK/webapp" && npm ci --no-audit --no-fund )

make -C "$WORK" dist

# The version is stamped AFTER the build on purpose: `make dist` runs
# `manifest apply`, which rewrites plugin.json from `git describe --tags`.
bundle="$(find "$WORK/dist" -maxdepth 1 -name '*.tar.gz' -print -quit)"
[ -n "$bundle" ] || { echo "build produced no bundle" >&2; exit 1; }

stage="$(mktemp -d)"
tar xzf "$bundle" -C "$stage"
python3 "$ROOT/scripts/stamp-plugin.py" "$stage/mattermost-ai/plugin.json" "$AGENTS_VERSION" "Agents (Mattermore)"

target="$OUT/mattermore-agents-$AGENTS_VERSION.tar.gz"
tar czf "$target" -C "$stage" mattermost-ai
rm -rf "$stage"
( cd "$OUT" && sha256sum "$(basename "$target")" > "$(basename "$target").sha256" )

echo "==> $target"
