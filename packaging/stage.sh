#!/bin/sh
# Stage the CI-built packages into an offworld-dist bundle for the Offworld
# Nexus publisher. Each target's packages go into its own release suite
# (deb@<codename> from packaging/targets), never into the release-independent
# any-distro suite: these builds are release-specific.
#
# Usage: packaging/stage.sh <version> <out-dir> [stage-dist.py options...]
#   e.g. packaging/stage.sh 10.6p2-pq1 "$RUNNER_TEMP/offworld-dist"
#        PYTHON="uv run python" packaging/stage.sh 10.6p2-pq1 /tmp/x --dry-run
# Expects the CI artifacts in dist/<target>-<arch>/ (amd64 and arm64; ARCHES
# overrides the list for local rehearsals).
set -eu

version=${1:?usage: $0 <version> <out-dir> [options]}
out=${2:?usage: $0 <version> <out-dir> [options]}
shift 2
repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"
mkdir -p build

: >build/stage-args
for arch in ${ARCHES:-amd64 arm64}; do
	for line in $(grep -v '^#' packaging/targets | awk 'NF {print $1 "=" $6}'); do
		target=${line%=*} dist=${line#*=}
		d=dist/$target-$arch
		[ -d "$d" ] || { echo "stage: missing $d" >&2; exit 1; }
		# Debug symbols and the regression-test package are not published.
		rm -f "$d"/*-dbgsym_*.deb "$d"/openssh-tests_*.deb
		echo "--file=deb@$dist:$arch:$d/*_$arch.deb" >>build/stage-args
	done
done

# shellcheck disable=SC2046,SC2086
exec ${PYTHON:-python3} packaging/stage-dist.py \
	--source openssh-pq \
	--channel stable \
	--version "$version" \
	--out "$out" \
	$(cat build/stage-args) \
	"$@"
