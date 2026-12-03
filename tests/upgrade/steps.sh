#!/bin/bash
# Upgrade test steps, run inside the test containers by tests/upgrade/run.sh.
#   srv  : starts on the distribution's stock OpenSSH, gets upgraded to ours
#   peer : stays on stock OpenSSH the whole time (old client / old server)
# /shared is a volume mounted in both. Results: PASS/FAIL/INFO lines.
set -u
export DEBIAN_FRONTEND=noninteractive LC_ALL=C

role=$1 step=$2
SH=/shared
LEGACY_ALG=ssh-mldsa44-ed25519@openssh.com
PQ_ALG=ssh-mldsa44-ed25519
SSHOPTS=(-o BatchMode=yes -o ConnectTimeout=10 -o IdentitiesOnly=yes)

pass() { echo "PASS [$role] $*"; }
fail() { echo "FAIL [$role] $*"; }
info() { echo "INFO [$role] $*"; }
check() { # check <description> <command...>
	local d=$1; shift
	if "$@" >/tmp/check.out 2>&1; then pass "$d"; else fail "$d"; sed 's/^/      /' /tmp/check.out | tail -15; fi
}
as_alice() { runuser -u alice -- "$@"; }
stock_is_legacy_pq() { ssh -Q key 2>/dev/null | grep -qx "$LEGACY_ALG"; }

wait_sshd() { # wait until something listens on 22 and 2222
	for _ in $(seq 1 30); do
		ss -Hltn | grep -q ':2222 ' && ss -Hltn | grep -q ':22 ' && return 0
		sleep 1
	done
	ss -Hltnp; return 1
}

ssh_units() {
	# With socket activation ssh.service only runs after a connection, so
	# its active state is noise; record the socket's instead.
	local sock_enabled; sock_enabled=$(systemctl is-enabled ssh.socket 2>/dev/null)
	printf 'ssh.socket enabled=%s active=%s\n' "$sock_enabled" "$(systemctl is-active ssh.socket 2>/dev/null)"
	if [ "$sock_enabled" = enabled ]; then
		printf 'ssh.service enabled=%s active=(socket-activated)\n' "$(systemctl is-enabled ssh.service 2>/dev/null)"
	else
		printf 'ssh.service enabled=%s active=%s\n' "$(systemctl is-enabled ssh.service 2>/dev/null)" "$(systemctl is-active ssh.service 2>/dev/null)"
	fi
}
# sshd -t/-T need the privilege separation directory, which only the running
# service creates (socket-activated Ubuntu may not have it yet).
sshd() { mkdir -p /run/sshd; command sshd "$@"; }

# Effective values of options an operator sets; defaults that legitimately
# change between OpenSSH versions (algorithm lists...) are not compared.
SSHD_KEYS='port|listenaddress|permitrootlogin|passwordauthentication|pubkeyauthentication|kbdinteractiveauthentication|trustedusercakeys|authorizedkeysfile|usepam|x11forwarding|maxauthtries|subsystem|acceptenv|printmotd|hostkey'
# sshd -T prints lowercase names up to 10.x and CamelCase later: normalise.
sshd_effective() { sshd -T -C user=alice,host=x,addr=127.0.0.1 2>&1 | awk '{ $1 = tolower($1); print }' | grep -E "^($SSHD_KEYS) " | grep -v '^hostkey ' \
	| sed 's/^permitrootlogin without-password$/permitrootlogin prohibit-password/' | sort; }  # same setting, alias renamed

snapshot() { # snapshot <dir>
	local d=$1; mkdir -p "$d"
	ssh_units >"$d/units"
	ss -Hltn | awk '{print $4}' | grep -E ':(22|2222)$' | sort -u >"$d/ports"
	# DSA host keys (made by older ssh-keygen -A) cannot be read by OpenSSH
	# >= 10.0, which removed DSA; the files stay untouched. Compare the rest.
	for f in /etc/ssh/ssh_host_*_key.pub; do
		case $f in *_dsa_key.pub) continue ;; esac
		ssh-keygen -l -f "$f"
	done 2>/dev/null | sort >"$d/hostkeys"
	ls /etc/ssh/ssh_host_dsa_key* 2>/dev/null | xargs -r sha256sum >"$d/dsa_files"
	sshd_effective >"$d/sshd_effective"
	# Files the admin changed. Unmodified conffiles (ssh_config...) are
	# legitimately replaced by dpkg on upgrade.
	sha256sum /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null >"$d/config_sums"
	dpkg-query -W -f '${db:Status-Abbrev} ${Package} ${Version}\n' 'openssh-*' ssh 2>/dev/null | awk '$1 == "ii" {print $2, $3}' | sort >"$d/packages"
	ssh -V 2>"$d/version"
	getent passwd sshd >"$d/sshd_user" || true
	getent group _ssh >"$d/ssh_group" || true
}

# First-boot host key generation can lose the race against the first
# connection; make sure keys exist and the enabled sshd unit is healthy.
ensure_hostkeys() {
	ssh-keygen -A >/dev/null
	systemctl reset-failed ssh.service ssh.socket 2>/dev/null
	if systemctl is-enabled -q ssh.socket 2>/dev/null; then systemctl restart ssh.socket; fi
	if systemctl is-enabled -q ssh.service 2>/dev/null; then systemctl restart ssh.service; fi
	return 0
}

case $role:$step in

srv:setup)
	systemctl is-system-running --wait >/dev/null 2>&1
	ensure_hostkeys
	useradd -m -s /bin/bash alice
	mkdir -p /etc/ssh/sshd_config.d
	cat >/etc/ssh/sshd_config.d/10-site.conf <<-EOF
		# site policy, like an admin would have
		Port 22
		Port 2222
		PasswordAuthentication no
		TrustedUserCAKeys /etc/ssh/user_ca.pub
		AcceptEnv LANG LC_* TEST_*
	EOF
	# A hand edit to the packaged sshd_config: must survive the upgrade.
	sed -i 's/^#\?MaxAuthTries .*/MaxAuthTries 5/' /etc/ssh/sshd_config
	grep -q '^MaxAuthTries 5' /etc/ssh/sshd_config || echo 'MaxAuthTries 5' >>/etc/ssh/sshd_config
	if stock_is_legacy_pq; then
		# Ubuntu 26.10: an admin who enabled the experimental PQ host key.
		ssh-keygen -q -t mldsa44-ed25519 -N '' -f /etc/ssh/ssh_host_mldsa44_ed25519_key
		cat >/etc/ssh/sshd_config.d/20-pq.conf <<-EOF
			HostKey /etc/ssh/ssh_host_ed25519_key
			HostKey /etc/ssh/ssh_host_ecdsa_key
			HostKey /etc/ssh/ssh_host_rsa_key
			HostKey /etc/ssh/ssh_host_mldsa44_ed25519_key
			HostKeyAlgorithms +$LEGACY_ALG
			PubkeyAcceptedAlgorithms +$LEGACY_ALG
		EOF
		info "stock OpenSSH has experimental $LEGACY_ALG: legacy PQ host key + config set up"
	fi
	touch /etc/ssh/user_ca.pub
	systemctl daemon-reload
	systemctl is-enabled -q ssh.socket 2>/dev/null && systemctl restart ssh.socket
	systemctl is-active -q ssh.service && systemctl restart ssh.service
	check "stock sshd listens on 22 and 2222" wait_sshd
	check "stock sshd config valid" sshd -t
	cp /etc/ssh/ssh_host_ed25519_key.pub "$SH/srv_host_ed25519.pub"
	;;

peer:setup)
	systemctl is-system-running --wait >/dev/null 2>&1
	ensure_hostkeys
	useradd -m -s /bin/bash alice
	for t in rsa ecdsa ed25519; do as_alice ssh-keygen -q -t $t -N '' -f /home/alice/.ssh/id_$t; done
	if stock_is_legacy_pq; then
		as_alice ssh-keygen -q -t mldsa44-ed25519 -N '' -f /home/alice/.ssh/id_mldsa44_ed25519
	fi
	ssh-keygen -q -t ed25519 -N '' -f /root/user_ca
	cp /home/alice/.ssh/id_ed25519.pub /tmp/certme.pub
	ssh-keygen -q -s /root/user_ca -I alice-cert -n alice -V +1d /tmp/certme.pub
	install -o alice -m 0644 /tmp/certme-cert.pub /home/alice/.ssh/id_ed25519-cert.pub
	cp /root/user_ca.pub "$SH/user_ca.pub"
	# certificate key is authorised through the CA only
	cat /home/alice/.ssh/id_{rsa,ecdsa}.pub >"$SH/alice_authorized_keys"
	[ -f /home/alice/.ssh/id_mldsa44_ed25519.pub ] && cat /home/alice/.ssh/id_mldsa44_ed25519.pub >>"$SH/alice_authorized_keys"
	;;

srv:authorize)
	install -m 0644 "$SH/user_ca.pub" /etc/ssh/user_ca.pub
	install -d -o alice -m 0700 /home/alice/.ssh
	install -o alice -m 0600 "$SH/alice_authorized_keys" /home/alice/.ssh/authorized_keys
	;;

peer:logins)
	# logins <phase>: before = learn host keys, after = they must not have changed
	phase=${3:-before}
	hk=(-o StrictHostKeyChecking=accept-new)
	[ "$phase" = after ] && hk=(-o StrictHostKeyChecking=yes)
	for port in 22 2222; do
		for k in rsa ecdsa; do
			check "$phase: stock client, $k key, port $port" \
				as_alice ssh "${SSHOPTS[@]}" "${hk[@]}" -p $port -i /home/alice/.ssh/id_$k alice@srv true
		done
		check "$phase: stock client, ed25519 CA certificate, port $port" \
			as_alice ssh "${SSHOPTS[@]}" "${hk[@]}" -p $port -i /home/alice/.ssh/id_ed25519 alice@srv true
	done
	sftp_ok() { echo pwd | runuser -u alice -- sftp -b - "${SSHOPTS[@]}" "${hk[@]}" -i /home/alice/.ssh/id_rsa alice@srv; }
	env_ok() { [ "$(runuser -u alice -- env TEST_X=ok ssh "${SSHOPTS[@]}" "${hk[@]}" -o SendEnv=TEST_X -i /home/alice/.ssh/id_rsa alice@srv 'echo $TEST_X')" = ok ]; }
	check "$phase: sftp subsystem" sftp_ok
	check "$phase: env passing (AcceptEnv)" env_ok
	if [ -f /home/alice/.ssh/id_mldsa44_ed25519 ]; then
		if [ "$phase" = before ]; then
			check "before: stock 10.5 client, legacy $LEGACY_ALG user key" \
				as_alice ssh "${SSHOPTS[@]}" "${hk[@]}" -o PubkeyAcceptedAlgorithms=$LEGACY_ALG -i /home/alice/.ssh/id_mldsa44_ed25519 alice@srv true
		else
			# 10.6 does not negotiate the experimental name on the wire
			# (upstream decision). A 10.5 client falls back to its other keys.
			if as_alice ssh "${SSHOPTS[@]}" "${hk[@]}" -i /home/alice/.ssh/id_mldsa44_ed25519 alice@srv true 2>/dev/null; then
				info "after: 10.5 client with ONLY its legacy ML-DSA key still logs in"
			else
				info "after: 10.5 client with ONLY its legacy ML-DSA key cannot log in (expected: upstream renamed the algorithm; use 10.6 or another key)"
			fi
			check "after: stock 10.5 client offering legacy ML-DSA + ed25519 keys falls back and logs in" \
				as_alice ssh -o BatchMode=yes -o StrictHostKeyChecking=yes -o IdentitiesOnly=yes -i /home/alice/.ssh/id_mldsa44_ed25519 -i /home/alice/.ssh/id_rsa alice@srv true
		fi
	fi
	;;

peer:long-session-start)
	# An interactive session open across the upgrade must survive it.
	rm -f "$SH/long_session.out"
	nohup runuser -u alice -- ssh "${SSHOPTS[@]}" -o StrictHostKeyChecking=yes -i /home/alice/.ssh/id_rsa alice@srv \
		'echo started; sleep 40; echo survived' >"$SH/long_session.out" 2>&1 &
	sleep 3
	check "long session started" grep -qx started "$SH/long_session.out"
	;;

peer:long-session-check)
	for _ in $(seq 1 60); do grep -qx survived "$SH/long_session.out" && break; sleep 1; done
	check "session opened before the upgrade survived it" grep -qx survived "$SH/long_session.out"
	;;

srv:snapshot)
	snapshot "$SH/srv-${3:?}"
	;;

srv:upgrade)
	# Same path as users: a repository + apt upgrade (apt's upgrade installs
	# new dependencies such as openssh-common, unlike apt-get upgrade).
	mkdir -p /srv/repo && cp /dist/*.deb /srv/repo/ && rm -f /srv/repo/*-dbgsym_*.deb
	(cd /srv/repo && dpkg-scanpackages --multiversion . >Packages 2>/dev/null)
	echo 'deb [trusted=yes] file:/srv/repo ./' >/etc/apt/sources.list.d/openssh-pq.list
	apt-get update -qq
	before=$(dpkg-query -W -f '${Package}\n' | sort)
	apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
		--with-new-pkgs upgrade >/tmp/upgrade.log 2>&1
	rc=$?
	cp /tmp/upgrade.log "$SH/upgrade.log"
	check "apt upgrade succeeded" test $rc = 0
	after=$(dpkg-query -W -f '${Package}\n' | sort)
	removed=$(comm -23 <(echo "$before") <(echo "$after"))
	check "upgrade removed no package" test -z "$removed"
	[ -z "$removed" ] || info "removed: $removed"
	check "no package left half-installed/unconfigured (dpkg --audit)" test -z "$(dpkg --audit)"
	if grep -qi 'pre-pq-migrate\|renamed' /tmp/upgrade.log; then info "postinst output: $(grep -i 'renamed\|migrate' /tmp/upgrade.log | tr '\n' ' ')"; fi
	;;

srv:compare)
	b=$SH/srv-before a=$SH/srv-after
	check "OpenSSH is now 10.6 (openssh-pq)" grep -q 'OpenSSH_10.6p2' "$a/version"
	check "all openssh packages are openssh-pq builds" bash -c "! grep -v '~pq' $a/packages | grep -q ."
	check "same systemd units enabled/active as before" diff "$b/units" "$a/units"
	check "still listening on the same ports" diff "$b/ports" "$a/ports"
	if [ -f /etc/ssh/ssh_host_mldsa44_ed25519_key.pub.pre-pq-migrate ]; then
		# The legacy ML-DSA host key was renamed, which changes its
		# fingerprint (the name is hashed). Same key material: the patched
		# ssh-keygen reads the backup under the new name.
		check "all previous classical host keys unchanged" bash -c "[ -z \"\$(comm -23 <(grep -v MLDSA $b/hostkeys) $a/hostkeys)\" ]"
		check "renamed ML-DSA host key is the same key" bash -c \
			"[ \"\$(ssh-keygen -l -f /etc/ssh/ssh_host_mldsa44_ed25519_key.pub.pre-pq-migrate)\" = \"\$(ssh-keygen -l -f /etc/ssh/ssh_host_mldsa44_ed25519_key.pub)\" ]"
	else
		check "all previous host keys unchanged" bash -c "[ -z \"\$(comm -23 $b/hostkeys $a/hostkeys)\" ]"
	fi
	check "DSA host key files (unusable since OpenSSH 10.0) left untouched" diff "$b/dsa_files" "$a/dsa_files"
	if [ -f /etc/ssh/sshd_config.d/20-pq.conf ]; then
		check "effective operator settings unchanged" diff "$b/sshd_effective" "$a/sshd_effective"
		check "20-pq.conf migrated to the new name" grep -q "^HostKeyAlgorithms +$PQ_ALG\$" /etc/ssh/sshd_config.d/20-pq.conf
		check "20-pq.conf backup kept" test -f /etc/ssh/sshd_config.d/20-pq.conf.pre-pq-migrate
		check "legacy host key rewritten to the new name" grep -q "^$PQ_ALG " /etc/ssh/ssh_host_mldsa44_ed25519_key.pub
	else
		check "effective operator settings unchanged" diff "$b/sshd_effective" "$a/sshd_effective"
		check "config files unchanged" diff "$b/config_sums" "$a/config_sums"
	fi
	check "hand-edited sshd_config kept (MaxAuthTries 5)" grep -qx 'MaxAuthTries 5' /etc/ssh/sshd_config
	check "sshd user still exists" test -s "$a/sshd_user"
	check "sshd config valid" sshd -t
	check "ML-DSA-44+Ed25519 host key present" test -s /etc/ssh/ssh_host_mldsa44_ed25519_key
	sed 's/^/      before: /' "$b/units"; sed 's/^/      after:  /' "$a/units"
	;;

srv:pq)
	# Full post-quantum session: ML-KEM key exchange, ML-DSA host key,
	# ML-DSA user key, all hybrid with X25519/Ed25519.
	as_alice ssh-keygen -q -t mldsa44-ed25519 -N '' -f /home/alice/.ssh/id_pq
	cat /home/alice/.ssh/id_pq.pub >>/home/alice/.ssh/authorized_keys
	ssh-keyscan -t $PQ_ALG -p 2222 localhost 2>/dev/null >/home/alice/.ssh/known_hosts
	chown alice /home/alice/.ssh/known_hosts
	check "ssh-keyscan sees an $PQ_ALG host key" grep -q " $PQ_ALG " /home/alice/.ssh/known_hosts
	out=$(as_alice ssh -v "${SSHOPTS[@]}" -o StrictHostKeyChecking=yes -p 2222 \
		-o KexAlgorithms=mlkem768x25519-sha256 -o HostKeyAlgorithms=$PQ_ALG -o PubkeyAcceptedAlgorithms=$PQ_ALG \
		-i /home/alice/.ssh/id_pq alice@localhost 'echo pq-ok' 2>/tmp/pq.log)
	check "PQ session works" test "$out" = pq-ok
	check "  kex: mlkem768x25519-sha256" grep -q 'kex: algorithm: mlkem768x25519-sha256' /tmp/pq.log
	check "  host key: $PQ_ALG" grep -q "kex: host key algorithm: $PQ_ALG" /tmp/pq.log
	check "  user key: $PQ_ALG" grep -q "Server accepts key: .*MLDSA44-ED25519" /tmp/pq.log
	check "no 'not using a post-quantum key exchange' warning" bash -c "! grep -qi 'not using a post-quantum' /tmp/pq.log"
	# Default client settings (no forcing) must pick ML-KEM by themselves.
	as_alice ssh -v "${SSHOPTS[@]}" -o StrictHostKeyChecking=no -i /home/alice/.ssh/id_pq alice@localhost true 2>/tmp/def.log
	check "default settings negotiate ML-KEM" grep -q 'kex: algorithm: mlkem768x25519-sha256' /tmp/def.log
	if [ -f /home/alice/.ssh/authorized_keys ] && grep -q "$LEGACY_ALG" "$SH/alice_authorized_keys"; then
		check "unconverted legacy entry in authorized_keys still parsed" ssh-keygen -l -f /home/alice/.ssh/authorized_keys
	fi
	check "ssh-pq-migrate installed" test -x /usr/bin/ssh-pq-migrate
	# (Ubuntu container images exclude /usr/share/man: look in the package.)
	check "ssh-pq-migrate man page shipped" bash -c "dpkg-deb -c /dist/openssh-client_*_\$(dpkg --print-architecture).deb | grep -q 'man1/ssh-pq-migrate.1'"
	;;

srv:outbound-key)
	ssh-keygen -q -t ed25519 -N '' -f /root/.ssh/id_out
	cp /root/.ssh/id_out.pub "$SH/srv_out.pub"
	;;

peer:accept-srv)
	cat "$SH/srv_out.pub" >>/home/alice/.ssh/authorized_keys 2>/dev/null || install -o alice -m 600 "$SH/srv_out.pub" /home/alice/.ssh/authorized_keys
	chown alice /home/alice/.ssh/authorized_keys; chmod 600 /home/alice/.ssh/authorized_keys
	;;

srv:outbound)
	check "upgraded client -> stock server on peer" ssh "${SSHOPTS[@]}" -o StrictHostKeyChecking=accept-new -i /root/.ssh/id_out alice@peer true
	;;

srv:downgrade)
	# Escape hatch: going back to the distribution's package must leave a
	# working sshd. On 26.10 the renamed config must be restored first,
	# which is what the .pre-pq-migrate backups are for.
	for f in /etc/ssh/sshd_config.d/*.pre-pq-migrate /etc/ssh/*.pre-pq-migrate; do
		[ -e "$f" ] && cp -p "$f" "${f%.pre-pq-migrate}" && info "restored ${f%.pre-pq-migrate} from backup"
	done
	rm -f /etc/apt/sources.list.d/openssh-pq.list; apt-get update -qq
	pkgs=$(awk '{print $1"="$2}' "$SH/srv-before/packages" | tr '\n' ' ')
	apt-get -y --allow-downgrades -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold install $pkgs >/tmp/down.log 2>&1
	rc=$?; cp /tmp/down.log "$SH/downgrade.log"
	check "downgrade to stock packages succeeded" test $rc = 0
	systemctl daemon-reload
	systemctl is-enabled -q ssh.socket 2>/dev/null && systemctl restart ssh.socket
	systemctl is-active -q ssh.service && systemctl restart ssh.service
	check "after downgrade: sshd listens on 22 and 2222" wait_sshd
	check "after downgrade: stock version back" bash -c "ssh -V 2>&1 | grep -v 10.6p2"
	check "after downgrade: config valid" sshd -t
	;;

srv:break-config)
	# A setting the stock sshd accepts but OpenSSH 10 removed (DSA).
	if sshd -t -o HostKeyAlgorithms=+ssh-dss >/dev/null 2>&1; then
		echo 'HostKeyAlgorithms +ssh-dss' >/etc/ssh/sshd_config.d/30-legacy.conf
		systemctl is-active -q ssh.service && systemctl restart ssh.service
		check "stock sshd accepts the legacy setting" sshd -t
	else
		info "stock sshd already rejects ssh-dss: scenario not applicable"
		touch "$SH/not-applicable"
	fi
	;;

srv:upgrade-must-refuse)
	[ -e "$SH/not-applicable" ] && exit 0
	mkdir -p /srv/repo && cp /dist/*.deb /srv/repo/ && rm -f /srv/repo/*-dbgsym_*.deb
	(cd /srv/repo && dpkg-scanpackages --multiversion . >Packages 2>/dev/null)
	echo 'deb [trusted=yes] file:/srv/repo ./' >/etc/apt/sources.list.d/openssh-pq.list
	apt-get update -qq 2>/dev/null
	apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
		--with-new-pkgs upgrade >/tmp/upgrade.log 2>&1
	rc=$?; cp /tmp/upgrade.log "$SH/upgrade-refused.log"
	check "upgrade refuses to configure openssh-server" test $rc != 0
	check "  and says why" grep -q 'openssh-pq: OpenSSH 10.6 rejects the current sshd configuration' /tmp/upgrade.log
	sed -n '/openssh-pq:/p' /tmp/upgrade.log | sed 's/^/      /'
	check "  and sshd is still running" bash -c "systemctl is-active -q ssh.service || systemctl is-active -q ssh.socket"
	;;

srv:fix-and-configure)
	[ -e "$SH/not-applicable" ] && exit 0
	rm -f /etc/ssh/sshd_config.d/30-legacy.conf
	dpkg --configure -a >/tmp/conf.log 2>&1
	rc=$?; cp /tmp/conf.log "$SH/configure.log"
	check "after fixing the config, dpkg --configure -a completes" test $rc = 0
	check "  OpenSSH is now 10.6" bash -c "ssh -V 2>&1 | grep -q 10.6p2"
	check "  dpkg --audit clean" test -z "$(dpkg --audit)"
	check "  sshd config valid" sshd -t
	;;

peer:quick-login)
	[ -e "$SH/not-applicable" ] && exit 0
	check "${3:-}: stock client logs in" as_alice ssh "${SSHOPTS[@]}" -o StrictHostKeyChecking=yes -i /home/alice/.ssh/id_rsa alice@srv true
	;;

peer:after-downgrade)
	check "after downgrade: stock client logs in" as_alice ssh "${SSHOPTS[@]}" -o StrictHostKeyChecking=yes -i /home/alice/.ssh/id_rsa alice@srv true
	;;

*)
	echo "unknown step $role:$step" >&2
	exit 2
	;;
esac
exit 0
