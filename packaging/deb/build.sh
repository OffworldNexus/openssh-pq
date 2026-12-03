#!/bin/sh
# Build the openssh-pq .debs for one target. Runs as root INSIDE the target
# container (see scripts/build.sh), with the repository mounted read-only.
#
# Usage: build.sh <target-id> <source-family> <version-suffix> <sources-dir> <out-dir>
#
# Environment:
#   RUN_UPSTREAM_TESTS=1  run OpenSSH's regression suite during the build
#                         (slow; CI turns it on)
set -eu

target=${1:?usage: $0 <target-id> <family> <suffix> <sources-dir> <out-dir>}
family=${2:?}
suffix=${3:?}
sources=${4:?}
out=${5:?}
repo=$(cd "$(dirname "$0")/../.." && pwd)

export DEBIAN_FRONTEND=noninteractive
profiles=noudeb,pkg.openssh.nognome
options="parallel=$(nproc)"
[ "${RUN_UPSTREAM_TESTS:-0}" = 1 ] || options="$options nocheck"

# Ubuntu images ship deb-src disabled; Debian images too. We do not need
# them: build dependencies are resolved from the unpacked source.
apt-get update -qq
# debhelper first: prepare.sh inspects what this release's debhelper offers.
apt-get install -y -qq --no-install-recommends dpkg-dev debhelper ca-certificates >/dev/null

work=$(mktemp -d /tmp/openssh-pq-build.XXXXXX)
cp "$sources"/openssh_* "$work/"
cd "$work"
dpkg-source --no-check -x openssh_*.dsc src >/dev/null # hashes already checked by fetch-sources.sh
"$repo/packaging/deb/prepare.sh" "$work/src" "$target" "$suffix"

cd "$work/src"
apt-get build-dep -y -qq --no-install-recommends -P "$profiles" . >/dev/null
DEB_BUILD_PROFILES=$(echo "$profiles" | tr , ' ') DEB_BUILD_OPTIONS=$options \
	dpkg-buildpackage -us -uc -sa -P"$profiles"

mkdir -p "$out"
cd "$work"
cp ./*.deb ./*.dsc ./*.debian.tar.* ./*.orig.tar.* ./*.buildinfo ./*.changes "$out/"
ls -l "$out"
echo "built $family/$target into $out"
