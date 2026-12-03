#!/bin/sh
# Turn an unpacked Debian/Ubuntu openssh source tree into an openssh-pq
# backport for the release this script runs on.
#
# Usage: prepare.sh <source-tree> <target-id> <version-suffix>
#
# Must run inside the target release (it asks apt which build dependencies
# exist there). Every edit is checked; the script fails rather than produce
# a package that silently lacks a change.
set -eu

src=${1:?usage: $0 <source-tree> <target-id> <version-suffix>}
target=${2:?}
suffix=${3:?}
repo=$(cd "$(dirname "$0")/../.." && pwd)
deb=$src/debian

die() { echo "prepare: $*" >&2; exit 1; }
have_pkg() { [ -n "$(apt-cache show --no-all-versions "$1" 2>/dev/null | sed -n 's/^Package: //p')" ]; }
provides() { apt-cache showpkg "$1" 2>/dev/null | sed -n '/^Reverse Provides:/,$p' | tail -n +2 | grep -q .; }
# Replace exactly one occurrence of a fixed string in a file.
replace_once() {
	f=$1 old=$2 new=$3
	n=$(grep -cxF -- "$old" "$f" || true)
	[ "$n" = 1 ] || die "$f: expected exactly one line '$old', found $n"
	OLD=$old NEW=$new perl -0pi -e 's/^\Q$ENV{OLD}\E$/$ENV{NEW}/m' "$f"
}

[ -f "$deb/changelog" ] || die "$src is not a Debian source tree"
. /etc/os-release

# 1. Our patch: read legacy ML-DSA key names.
cp "$repo/patches/0001-accept-legacy-mldsa44-ed25519-names.patch" \
	"$deb/patches/openssh-pq-legacy-mldsa-names.patch"
echo openssh-pq-legacy-mldsa-names.patch >>"$deb/patches/series"

# 2. ssh-pq-migrate(1) in openssh-client.
install -m 0755 "$repo/tools/ssh-pq-migrate" "$deb/ssh-pq-migrate"
install -m 0644 "$repo/tools/ssh-pq-migrate.1" "$deb/ssh-pq-migrate.1"
echo 'debian/ssh-pq-migrate usr/bin' >>"$deb/openssh-client.install"
echo 'debian/ssh-pq-migrate.1' >>"$deb/openssh-client.manpages"

# 3. openssh-server postinst: migrate /etc/ssh before anything parses
#    sshd_config (sshd -G fails on the old algorithm names, which would leave
#    sshd unable to restart).
replace_once "$deb/openssh-server.postinst" 'if [ "$action" = configure ]; then' \
'if [ "$action" = configure ]; then
	# openssh-pq: rename OpenSSH 10.4/10.5 experimental ML-DSA names in
	# /etc/ssh (config, host keys) before sshd_config is parsed.
	if [ -z "${DPKG_ROOT:-}" ] && [ -x /usr/bin/ssh-pq-migrate ]; then
		ssh-pq-migrate --system --quiet || true
	fi'

# 3b. Refuse to configure, and therefore to restart sshd, when the new sshd
#     rejects the current configuration (options or algorithms that OpenSSH
#     removed, e.g. ssh-dss since 10.0). Failing here leaves the running
#     daemon alone; on upgrades from < 9.8 it also keeps the old binary in
#     place (the sshd.session-split diversion is only lifted below).
replace_once "$deb/openssh-server.postinst" '	create_keys' \
'	create_keys
	# openssh-pq: never restart into a configuration the new sshd rejects.
	if [ -z "${DPKG_ROOT:-}" ] && [ -f /etc/ssh/sshd_config ]; then
		new_sshd=/usr/sbin/sshd
		[ -e /usr/sbin/sshd.session-split ] && new_sshd=/usr/sbin/sshd.session-split
		mkdir -p /run/sshd
		if ! sshd_test=$("$new_sshd" -t 2>&1); then
			echo "openssh-pq: OpenSSH 10.6 rejects the current sshd configuration:" >&2
			printf "%s\n" "$sshd_test" | sed "s/^/    /" >&2
			if [ "$new_sshd" != /usr/sbin/sshd ]; then
				# Upgrade from < 9.8: the previous sshd binary is still
				# in place (diversion). Ubuntu stops sshd in preinst;
				# bring the previous version back up.
				if [ -d /run/systemd/system ]; then
					for unit in ssh.socket ssh.service; do
						if systemctl is-enabled -q "$unit" 2>/dev/null; then
							systemctl start "$unit" || true
						fi
					done
				else
					invoke-rc.d ssh start || true
				fi
				echo "openssh-pq: sshd keeps running the previous version; nothing was switched over." >&2
			elif systemctl is-active -q ssh.service 2>/dev/null || systemctl is-active -q ssh.socket 2>/dev/null; then
				echo "openssh-pq: sshd was not restarted; the running listener is unchanged." >&2
			else
				echo "openssh-pq: WARNING: sshd is NOT running (it was stopped for the upgrade)." >&2
			fi
			echo "openssh-pq: fix the configuration, then run: dpkg --configure -a" >&2
			exit 1
		fi
	fi'

# 4. Build dependencies that older releases do not have.
if ! have_pkg libwtmpdb-dev; then
	# wtmpdb only exists from Debian 13 / Ubuntu 26.04; keep utmp/wtmp.
	sed -i '/^ libwtmpdb-dev,$/d' "$deb/control"
	if grep -q '^confflags += --with-wtmpdb$' "$deb/rules"; then
		replace_once "$deb/rules" 'confflags += --with-wtmpdb' '# openssh-pq: no wtmpdb on this release'
	fi
fi
if ! have_pkg libselinux-dev; then
	sed -i 's/^ libselinux-dev \[linux-any\],$/ libselinux1-dev [linux-any],/' "$deb/control"
fi
if ! have_pkg systemd-dev && grep -q '^ systemd-dev,$' "$deb/control"; then
	# Before the systemd-dev split, systemd.pc came with systemd itself.
	sed -i 's/^ systemd-dev,$/ systemd,/' "$deb/control"
fi
if grep -q '^ dh-sequence-installsysusers,$' "$deb/control" && ! provides dh-sequence-installsysusers; then
	# debhelper 13.6 (Ubuntu 22.04) ships dh_installsysusers but not the
	# sequence add-on: call it explicitly so sshd/_ssh still get created.
	command -v dh_installsysusers >/dev/null || die "no dh_installsysusers on $PRETTY_NAME"
	sed -i '/^ dh-sequence-installsysusers,$/d' "$deb/control"
	grep -q '^execute_before_dh_installdeb' "$deb/rules" && die "rules already has execute_before_dh_installdeb"
	printf '\n# openssh-pq: no installsysusers dh sequence on this release\nexecute_before_dh_installdeb:\n\tdh_installsysusers\n' >>"$deb/rules"
fi

# 5. Keep systemd units where this release's stock package has them.
#    Moving a file between /lib and /usr/lib across an upgrade on a
#    merged-/usr system makes dpkg delete the new file when it removes the
#    old path (DEP17), so ssh.service would vanish. Debian 12 and Ubuntu
#    22.04 ship units in /lib/systemd/system.
stock=$(mktemp -d)
(cd "$stock" && apt-get download -qq openssh-server >/dev/null 2>&1) || die "cannot download stock openssh-server"
if dpkg-deb -c "$stock"/openssh-server_*.deb | awk '{print $6}' | grep -qx './lib/systemd/system/ssh.service'; then
	for f in "$deb/openssh-server.install" "$deb/openssh-server.links"; do
		[ -f "$f" ] || continue
		sed -i 's#usr/lib/systemd/system\([ /]\|$\)#lib/systemd/system\1#g' "$f"
		# Same releases' systemd.pc also puts generators under /lib, which
		# is where the build installs Ubuntu's sshd-socket-generator.
		sed -i 's#usr/lib/systemd/system-generators#lib/systemd/system-generators#g' "$f"
	done
	grep -q 'lib/systemd/system' "$deb/openssh-server.install" || die "unit relocation failed"
	echo "prepare: systemd system units kept in /lib/systemd/system (stock layout)"
fi
rm -rf "$stock"

# 6. Changelog entry with our version.
src_version=$(dpkg-parsechangelog -l "$deb/changelog" -S Version)
version=$src_version$suffix
{
	cat <<EOF
openssh ($version) $VERSION_CODENAME; urgency=medium

  * openssh-pq backport of $src_version to $PRETTY_NAME ($target).
  * Read OpenSSH 10.4/10.5 experimental ML-DSA-44+Ed25519 key names
    (ssh-mldsa44-ed25519@openssh.com) so existing keys keep working.
  * Add ssh-pq-migrate(1) and run it on /etc/ssh when openssh-server is
    configured.

 -- Offworld Nexus openssh-pq <packages@offworld.nexus>  $(date -R -d "@${SOURCE_DATE_EPOCH:-$(date +%s)}")

EOF
	cat "$deb/changelog"
} >"$deb/changelog.new"
mv "$deb/changelog.new" "$deb/changelog"

echo "prepared openssh $version for $PRETTY_NAME"
