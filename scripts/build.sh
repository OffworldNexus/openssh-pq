#!/bin/sh
# Build one or more targets locally in Docker.
# Usage: scripts/build.sh [target-id...]   (default: all targets)
# Output: dist/<target-id>/
set -eu

repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"
[ $# -gt 0 ] || set -- $(grep -v '^#' packaging/targets | awk 'NF {print $1}')

for target in "$@"; do
	line=$(awk -v t="$target" '$1 == t' packaging/targets)
	[ -n "$line" ] || { echo "unknown target: $target" >&2; exit 1; }
	read -r _ format image family suffix _dist <<EOF
$line
EOF
	packaging/fetch-sources.sh "$family" "build/sources/$family" >/dev/null
	rm -rf "dist/$target"
	mkdir -p "dist/$target"
	echo ">>> $target ($image)"
	docker run --rm \
		-v "$repo:/repo:ro" \
		-v "$repo/build/sources/$family:/sources:ro" \
		-v "$repo/dist/$target:/out" \
		-e RUN_UPSTREAM_TESTS="${RUN_UPSTREAM_TESTS:-0}" \
		-e SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct)}" \
		"$image" sh -c "/repo/packaging/$format/build.sh '$target' '$family' '$suffix' /sources /out; rc=\$?; chown -R $(id -u):$(id -g) /out; exit \$rc" \
		>"dist/$target.log" 2>&1 || { echo "FAILED $target, see dist/$target.log" >&2; tail -30 "dist/$target.log" >&2; exit 1; }
	echo "ok $target"
done
