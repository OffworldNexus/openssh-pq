#!/bin/sh
# Lab for the legacy ML-DSA name handling: builds upstream OpenSSH 10.5p1
# (experimental names), stock 10.6p2 and 10.6p2 + our patch in a Debian 13
# container, then runs scenario.sh (keys made by 10.5, read/used/migrated by
# 10.6). Tarballs are verified against the OpenSSH release key.
#
# Usage: tests/legacy-names/run.sh
set -eu

repo=$(cd "$(dirname "$0")/../.." && pwd)
work=$repo/build/legacy-names
# OpenSSH portable release signing key (Damien Miller)
RELEASE_KEY_FPR=7168B983815A5EEF59A4ADFD2A3F414E736060BA
mkdir -p "$work/src"
cd "$work/src"
for v in 10.5p1 10.6p2; do
	for f in openssh-$v.tar.gz openssh-$v.tar.gz.asc; do
		[ -f "$f" ] || curl -fsSL --retry 5 -o "$f" "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/$f"
	done
done
[ -f RELEASE_KEY.asc ] || curl -fsSL -o RELEASE_KEY.asc https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/RELEASE_KEY.asc
gpg --dearmor <RELEASE_KEY.asc >release.gpg
for v in 10.5p1 10.6p2; do
	gpgv --status-fd 1 --keyring ./release.gpg openssh-$v.tar.gz.asc openssh-$v.tar.gz 2>/dev/null |
		grep -q "VALIDSIG $RELEASE_KEY_FPR" || { echo "bad signature on openssh-$v.tar.gz" >&2; exit 1; }
done

name=openssh-pq-legacy-names
docker rm -f "$name" >/dev/null 2>&1 || true
trap 'docker rm -f "$name" >/dev/null 2>&1 || true' EXIT
docker run -d --name "$name" \
	-v "$work/src:/src:ro" -v "$repo/patches:/patches:ro" -v "$repo/tools:/tools:ro" \
	-v "$repo/tests/legacy-names:/lab:ro" debian:trixie sleep infinity >/dev/null
docker exec "$name" sh /lab/build-upstream.sh
docker exec "$name" sh /lab/scenario.sh | tee "$work/result.log"
grep -q '^FAILURES: 0$' "$work/result.log"
