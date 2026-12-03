# openssh-pq

OpenSSH 10.6 for Linux releases that still ship an older one.
**Landing page: https://offworldnexus.github.io/openssh-pq/**

On 2 December 2026, Amazon, Anthropic, Apple, Cloudflare, Google, Microsoft,
OpenAI and Oracle [jointly backed](https://openai.com/index/joint-statement-post-quantum-cryptography/)
the [U.S. government's call](https://www.cisa.gov/news-events/news/joint-statement-recent-advances-cryptographic-and-cybersecurity-capabilities)
to move to NIST's post-quantum algorithms as soon as possible. This project
does that for SSH on the Debian and Ubuntu releases people actually run.

OpenSSH 10.6 is the first release where a whole SSH session can be
post-quantum:

| Part of the session | Algorithm | Default in 10.6 |
| --- | --- | --- |
| Key exchange | `mlkem768x25519-sha256` (ML-KEM-768 + X25519) | yes (since 10.0) |
| Host key | `ssh-mldsa44-ed25519` (ML-DSA-44 + Ed25519) | enabled; needs a host key of that type |
| User key | `ssh-mldsa44-ed25519` | enabled; needs `ssh-keygen -t mldsa44-ed25519` |

Both are hybrids: an attacker has to break the classical *and* the
post-quantum half.

openssh-pq rebuilds each distribution's **own** OpenSSH 10.6 packaging
(Debian's for Debian, Ubuntu's for Ubuntu) for its stable releases, so PAM,
SELinux, systemd units, socket activation, debconf and config layout behave
exactly as the distribution intends. Packages keep the distribution's names
and replace the stock ones on a normal upgrade.

## Targets

| Release | Stock OpenSSH | openssh-pq version |
| --- | --- | --- |
| Debian 12 bookworm | 9.2p1 | `1:10.6p2-1~pq12+1` |
| Debian 13 trixie | 10.0p1 | `1:10.6p2-1~pq13+1` |
| Ubuntu 22.04 jammy | 8.9p1 | `1:10.6p2-1ubuntu1~pq22.04.1` |
| Ubuntu 24.04 noble | 9.6p1 | `1:10.6p2-1ubuntu1~pq24.04.1` |
| Ubuntu 26.04 resolute | 10.2p1 | `1:10.6p2-1ubuntu1~pq26.04.1` |
| Ubuntu 26.10 stonking | 10.5p1 (experimental ML-DSA names) | `1:10.6p2-1ubuntu1~pq26.10.1` |

Our versions sort above every stock package of the release and below the
official `1:10.6p2-1` / `1:10.6p2-1ubuntu1`, so a later official 10.6 replaces
ours on a distribution upgrade.

Install: see [docs/install.md](docs/install.md)
(`curl -fsSL https://offworld-nexus.app/install.sh | sudo sh && sudo apt upgrade`).

Enterprise Linux (RHEL, Rocky, Alma, Oracle, CentOS Stream 8/9/10), Fedora
44 and Amazon Linux 2023 are in progress; see `docs/maintaining.md`.

## What we change

Only three things on top of the distribution's 10.6 package:

1. **Old ML-DSA key names still load.** OpenSSH 10.4 and 10.5 (Ubuntu 26.10)
   shipped ML-DSA-44+Ed25519 as an experiment named
   `ssh-mldsa44-ed25519@openssh.com`; 10.6 renamed it `ssh-mldsa44-ed25519`
   and stopped reading the old name. The keys and signatures are
   byte-identical, so our builds keep *reading* keys stored under the old name
   (private keys, including encrypted ones, `authorized_keys`, `known_hosts`,
   `*.pub`). Configuration, negotiation and signatures stay strict: nothing
   is ever sent or accepted on the network under the old name
   ([patch](patches/0001-accept-legacy-mldsa44-ed25519-names.patch)).
2. **[`ssh-pq-migrate`](tools/ssh-pq-migrate)** rewrites those files to the new
   names (with backups), so they work with any OpenSSH ≥ 10.6. See
   `man ssh-pq-migrate`.
3. **`openssh-server` runs `ssh-pq-migrate --system` on upgrade**, before
   anything parses `sshd_config`: 10.6 refuses to start with an unknown
   algorithm name in its configuration, which would otherwise lock out
   Ubuntu 26.10 admins who enabled the experimental key.

## Making a host fully post-quantum

After the upgrade, the key exchange is already post-quantum with any client
running OpenSSH ≥ 9.9. The server gets an `ssh_host_mldsa44_ed25519_key` on
upgrade (unless `sshd_config` lists `HostKey` lines explicitly; then add one).
For user keys:

```sh
ssh-keygen -t mldsa44-ed25519
ssh-copy-id -i ~/.ssh/id_mldsa44_ed25519 host
```

Clients older than 10.6 keep working with the classical algorithms.

## Testing

Every target goes through [`tests/upgrade`](tests/upgrade): two containers
running systemd, one upgraded from the stock OpenSSH and one left stock.
Before the upgrade, users log in with RSA, ECDSA and Ed25519 keys and an
Ed25519 CA certificate, on two ports, with sftp and environment passing,
using a hand-edited `sshd_config` and a drop-in. A session is held open
across `apt upgrade`. The test then checks that:

- the same systemd units are enabled and active and the same ports listen
- host keys, effective settings and edited config files are unchanged
- the stock client still logs in with every key and the open session
  survives
- a fully post-quantum session (ML-KEM + ML-DSA host key + ML-DSA user key)
  works and is chosen by default for the key exchange
- the upgraded client reaches a stock server
- downgrading to the stock packages leaves a working sshd

[`tests/legacy-names`](tests/legacy-names) checks the old-name handling against
real OpenSSH 10.5 keys.

```sh
scripts/build.sh debian12          # -> dist/debian12/
tests/upgrade/run.sh debian12
tests/legacy-names/run.sh
```
