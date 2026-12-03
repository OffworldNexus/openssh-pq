#!/bin/sh
# Download the pinned source package files of one family into DEST and
# verify their SHA256 against packaging/sources.lock.
# Usage: packaging/fetch-sources.sh <family> <dest-dir>
set -eu

family=${1:?usage: $0 <family> <dest-dir>}
dest=${2:?usage: $0 <family> <dest-dir>}
lock=$(dirname "$0")/sources.lock

grep -q "^$family " "$lock" || { echo "fetch-sources: unknown family $family" >&2; exit 1; }
mkdir -p "$dest"
# shellcheck disable=SC2034 # version is informative
grep -v '^#' "$lock" | while read -r fam version file sha url; do
	[ "$fam" = "$family" ] || continue
	if [ ! -f "$dest/$file" ] || ! echo "$sha  $dest/$file" | sha256sum -c --status; then
		curl -fsSL --retry 5 --retry-all-errors -o "$dest/$file.part" "$url"
		mv "$dest/$file.part" "$dest/$file"
	fi
	if ! echo "$sha  $dest/$file" | sha256sum -c --status; then
		echo "fetch-sources: SHA256 mismatch for $file" >&2
		rm -f "$dest/$file"
		exit 1
	fi
	echo "ok $file"
done
