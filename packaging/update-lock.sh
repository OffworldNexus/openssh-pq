#!/bin/sh
# Print sources.lock lines for the current openssh source package of a family:
#   debian -> Debian unstable (sid), ubuntu -> Ubuntu's development series.
# Files are fetched with `apt-get source` inside the distribution's own
# container, so they are checked against its signed archive before we hash
# them. Review the output, then replace that family's lines in
# packaging/sources.lock.
#
# Usage: packaging/update-lock.sh <debian|ubuntu>
set -eu

family=${1:?usage: $0 <debian|ubuntu>}
case $family in
debian) image=debian:sid sources=/etc/apt/sources.list.d/debian.sources ;;
ubuntu) image=ubuntu:devel sources=/etc/apt/sources.list.d/ubuntu.sources ;;
*) echo "unknown family $family" >&2; exit 1 ;;
esac

out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
docker run --rm -v "$out:/out" "$image" sh -c "
	sed -i 's/^Types: deb\$/Types: deb deb-src/' $sources
	apt-get update -qq && cd /out && apt-get source -qq --download-only openssh >/dev/null 2>&1
	dpkg-parsechangelog >/dev/null 2>&1 || true
	chown -R $(id -u):$(id -g) /out" >/dev/null

dsc=$(ls "$out"/openssh_*.dsc)
version=$(sed -n 's/^Version: //p' "$dsc")
for f in "$out"/openssh_*; do
	name=${f##*/}
	sha=$(sha256sum "$f" | cut -d' ' -f1)
	case $family in
	debian)
		# snapshot.debian.org serves files by SHA1: permanent URL.
		sha1=$(sha1sum "$f" | cut -d' ' -f1)
		url=https://snapshot.debian.org/file/$sha1
		;;
	ubuntu)
		url=https://launchpad.net/ubuntu/+archive/primary/+sourcefiles/openssh/$version/$name
		;;
	esac
	echo "$family $version $name $sha $url"
done
