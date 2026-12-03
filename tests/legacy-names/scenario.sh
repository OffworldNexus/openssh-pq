#!/bin/sh
# Keys made by 10.5 (experimental names) vs stock and patched 10.6, plus ssh-pq-migrate (run by run.sh).
set -u
O=ssh-mldsa44-ed25519@openssh.com
ok() { echo "PASS $*"; }; ko() { echo "FAIL $*"; FAILS=$((FAILS+1)); }; FAILS=0
id sshd >/dev/null 2>&1 || useradd -r -d /var/empty -s /usr/sbin/nologin sshd; mkdir -p /var/empty
rm -rf /t /t2 /tmp/mig.* && mkdir -p /t && cd /t
K5=/opt/ssh105/bin/ssh-keygen; K6=/opt/ssh106/bin/ssh-keygen; KP=/opt/ssh106pq/bin/ssh-keygen
# --- legacy material from 10.5
$K5 -q -t mldsa44-ed25519 -N '' -C plain -f id_plain
$K5 -q -t mldsa44-ed25519 -N 'sekrit' -C enc -f id_enc
$K5 -q -t mldsa44-ed25519 -N '' -f hostkey
$K5 -q -t ed25519 -N '' -f ca
$K5 -q -s ca -I certid -n root -V +1d id_plain.pub && ls id_plain-cert.pub >/dev/null
head -c 60 id_plain.pub; echo
cp id_plain.pub authorized_keys; printf 'command="echo hi there",no-pty %s\n' "$(cat id_enc.pub)" >> authorized_keys
printf '[127.0.0.1]:2222 %s\n' "$(cut -d' ' -f1,2 hostkey.pub)" > known_hosts
cp known_hosts known_hosts.hashed; $K5 -H -f known_hosts.hashed >/dev/null 2>&1; rm -f known_hosts.hashed.old
printf 'HostKeyAlgorithms +%s\nPubkeyAcceptedAlgorithms +%s\n' $O $O > ssh_config
# --- stock 10.6 cannot read legacy (the problem we fix)
$K6 -l -f id_plain.pub >/dev/null 2>&1 && ko "stock 10.6 reads legacy pub (unexpected)" || ok "stock 10.6 rejects legacy .pub (as expected)"
$K6 -y -f id_plain >/dev/null 2>&1 && ko "stock 10.6 reads legacy private" || ok "stock 10.6 rejects legacy private key (as expected)"
# --- patched 10.6 reads everything
F5=$($K5 -l -f id_plain.pub | awk '{print $2}'); FP=$($KP -l -f id_plain.pub 2>&1 | awk '{print $2}')
[ -n "$FP" ] && [ "$FP" != "$F5" ] && ok "patched reads legacy .pub (fingerprint is of the renamed blob: $FP)" || ko "patched .pub: $FP vs $F5"
$KP -y -f id_plain > y.pub 2>/dev/null && grep -q '^ssh-mldsa44-ed25519 ' y.pub && ok "patched reads legacy private key, emits new name" || ko "patched -y"
$KP -y -P sekrit -f id_enc 2>/dev/null | grep -q '^ssh-mldsa44-ed25519 ' && ok "patched reads encrypted legacy private key" || ko "patched encrypted -y"
$KP -F '[127.0.0.1]:2222' -f known_hosts.hashed 2>/dev/null | grep -q mldsa && ok "patched reads hashed legacy known_hosts" || ko "hashed known_hosts"
$K6 -F '[127.0.0.1]:2222' -f known_hosts.hashed 2>/dev/null | grep -q mldsa && ko "stock 10.6 reads legacy known_hosts (unexpected)" || ok "stock 10.6 cannot look up legacy known_hosts (as expected)"
$KP -L -f id_plain-cert.pub >/dev/null 2>&1 && ok "patched parses legacy cert file" || ko "patched parse cert"
# config must stay strict
/opt/ssh106pq/bin/ssh -G -F ssh_config localhost >/dev/null 2>&1 && ko "patched accepts legacy name in config (should be strict)" || ok "config with legacy names still rejected (strict)"
# --- end to end, unconverted keys, patched 10.6 client & server
mkdir -p /root/.ssh; cp authorized_keys /root/.ssh/authorized_keys; chmod 600 /root/.ssh/authorized_keys
cat > sshd_config <<C
Port 2222
ListenAddress 127.0.0.1
HostKey /t/hostkey
PermitRootLogin prohibit-password
AuthorizedKeysFile /root/.ssh/authorized_keys
StrictModes no
PidFile /t/sshd.pid
C
/opt/ssh106pq/sbin/sshd -f /t/sshd_config -E /t/sshd.log && sleep 1
PQOPTS="-o KexAlgorithms=mlkem768x25519-sha256 -o HostKeyAlgorithms=ssh-mldsa44-ed25519 -o PubkeyAcceptedAlgorithms=ssh-mldsa44-ed25519 -o UserKnownHostsFile=/t/known_hosts -o StrictHostKeyChecking=yes -o BatchMode=yes -o IdentitiesOnly=yes -F none -p 2222"
out=$(/opt/ssh106pq/bin/ssh $PQOPTS -v -i /t/id_plain root@127.0.0.1 echo connected 2>/t/c.log)
[ "$out" = connected ] && grep -q "kex: algorithm: mlkem768x25519-sha256" /t/c.log && grep -q "host key algorithm: ssh-mldsa44-ed25519" /t/c.log && ok "e2e PQ (mlkem + mldsa host + mldsa user) with UNCONVERTED legacy files" || { ko "e2e unconverted"; tail -5 /t/c.log; tail -5 /t/sshd.log; }
# stock 10.5 client must NOT get mldsa against us (strict wire), but still connect classically
/opt/ssh105/bin/ssh -F none -p 2222 -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no -o BatchMode=yes -o IdentitiesOnly=yes -o HostKeyAlgorithms=$O -o PubkeyAcceptedAlgorithms=$O -i /t/id_plain root@127.0.0.1 true 2>/dev/null && ko "10.5 negotiated legacy name on wire" || ok "legacy name not negotiable on the wire (strict)"
kill $(cat /t/sshd.pid); sleep 1
# --- migration tool
cp -a /t /t2; cd /t2
sh /tools/ssh-pq-migrate -n /t2 >/dev/null 2>&1; [ $? = 2 ] && ok "dry-run reports pending, exit 2" || ko "dry-run exit"
cmp -s /t/authorized_keys /t2/authorized_keys && ok "dry-run changed nothing" || ko "dry-run changed files"
chmod 640 id_plain; SSH_KEYGEN=$KP sh /tools/ssh-pq-migrate /t2 > /tmp/mig.out 2> /tmp/mig.err; rc=$?
cat /tmp/mig.out /tmp/mig.err | sed 's/^/    /'
[ $rc = 2 ] && ok "migrate exit 2 (encrypted key + cert need manual action)" || ko "migrate rc=$rc"
for f in id_plain.pub id_enc.pub hostkey.pub authorized_keys known_hosts known_hosts.hashed ssh_config; do grep -q "$O" $f && ko "$f still has legacy name" || ok "$f migrated"; done
[ "$(stat -c %a id_plain)" = 640 ] && ok "private key mode preserved" || ko "mode $(stat -c %a id_plain)"; chmod 600 id_plain
$K6 -y -f id_plain >/dev/null 2>&1 && ok "stock 10.6 reads migrated private key" || ko "stock read migrated private"
F6=$($K6 -l -f id_plain.pub | awk '{print $2}'); [ "$F6" = "$FP" ] && ok "migrated fingerprint (stock 10.6) == patched-on-legacy fingerprint" || ko "fp $F6 vs $FP"
grep -q 'command="echo hi there",no-pty ssh-mldsa44-ed25519 ' authorized_keys && ok "authorized_keys options preserved" || ko "options"
/opt/ssh106/bin/ssh -G -F ssh_config localhost >/dev/null 2>&1 && ok "stock 10.6 accepts migrated ssh_config" || ko "migrated config"
$K6 -F '[127.0.0.1]:2222' -f known_hosts.hashed 2>/dev/null | grep -q mldsa && ok "stock 10.6 reads migrated hashed known_hosts" || ko "hashed kh stock"
# e2e with STOCK 10.6 on migrated files
cp authorized_keys /root/.ssh/authorized_keys; sed -i 's#/t/#/t2/#' sshd_config
/opt/ssh106/sbin/sshd -f /t2/sshd_config -E /t2/sshd.log && sleep 1
out=$(/opt/ssh106/bin/ssh $(echo $PQOPTS | sed 's#/t/#/t2/#g') -v -i /t2/id_plain root@127.0.0.1 echo connected 2>/t2/c.log)
[ "$out" = connected ] && grep -q "host key algorithm: ssh-mldsa44-ed25519" /t2/c.log && ok "e2e PQ with STOCK 10.6 on migrated files" || { ko "e2e migrated"; tail -5 /t2/c.log; }
kill $(cat /t2/sshd.pid)
SSH_KEYGEN=$KP sh /tools/ssh-pq-migrate /t2 >/dev/null 2>&1; echo "    idempotent rerun rc=$? (2 expected: enc key/cert remain)"
echo "FAILURES: $FAILS"
