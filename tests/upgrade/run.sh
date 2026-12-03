#!/bin/sh
# Upgrade test for one target: stock OpenSSH -> openssh-pq -> stock again,
# with real systemd, a stock peer, and a session kept open across the
# upgrade. Needs dist/<target>/ (scripts/build.sh) and Docker.
#
# Usage: tests/upgrade/run.sh <target-id> [standard|broken-config]
#   standard       full upgrade / PQ / downgrade test (default)
#   broken-config  the admin has a setting OpenSSH 10 removed: the upgrade
#                  must refuse to configure and leave sshd running
# Exit status: 0 if every check passed. Full log: dist/<target>.upgrade.log
set -eu

target=${1:?usage: $0 <target-id> [standard|broken-config]}
scenario=${2:-standard}
repo=$(cd "$(dirname "$0")/../.." && pwd)
cd "$repo"
line=$(awk -v t="$target" '$1 == t' packaging/targets)
[ -n "$line" ] || { echo "unknown target $target" >&2; exit 1; }
read -r _ format image _ _ _ <<EOF
$line
EOF
ls "dist/$target"/*.deb >/dev/null 2>&1 || { echo "no packages in dist/$target; run scripts/build.sh $target" >&2; exit 1; }

name=openssh-pq-test-$target
log=dist/$target.$scenario.log
cleanup() {
	docker rm -f "$name-srv" "$name-peer" >/dev/null 2>&1 || true
	docker network rm "$name" >/dev/null 2>&1 || true
	docker volume rm "$name" >/dev/null 2>&1 || true
}
# KEEP=1 leaves the containers running for debugging.
[ "${KEEP:-0}" = 1 ] || trap cleanup EXIT
cleanup

docker build -q -t "$name" --build-arg IMAGE="$image" -f "tests/upgrade/Dockerfile.$format" tests/upgrade >/dev/null
docker network create "$name" >/dev/null
docker volume create "$name" >/dev/null
for role in srv peer; do
	docker run -d --name "$name-$role" --hostname "$role" --network "$name" --network-alias "$role" \
		--privileged --cgroupns=private --tmpfs /run --tmpfs /run/lock \
		-v "$repo/tests/upgrade:/t:ro" -v "$repo/dist/$target:/dist:ro" -v "$name:/shared" \
		"$name" >/dev/null
done

step() { docker exec "$name-$1" bash /t/steps.sh "$@" 2>&1 | tee -a "$log"; }

: >"$log"
echo "### $target ($image), $scenario" | tee -a "$log"
step srv setup
step peer setup
step srv authorize
step peer logins before
if [ "$scenario" = broken-config ]; then
	step srv break-config
	step srv upgrade-must-refuse
	step peer quick-login "while half-upgraded"
	step srv fix-and-configure
	step peer quick-login "after completing the upgrade"
else
step srv snapshot before
step peer long-session-start
step srv upgrade
step srv snapshot after
step srv compare
step peer logins after
step peer long-session-check
step srv pq
step srv outbound-key
step peer accept-srv
step srv outbound
step srv downgrade
step peer after-downgrade
fi

pass=$(grep -c '^PASS' "$log" || true)
fail=$(grep -c '^FAIL' "$log" || true)
echo "### $target: $pass passed, $fail failed" | tee -a "$log"
[ "$fail" = 0 ]
