# Maintaining openssh-pq

## Layout

| Path | What |
| --- | --- |
| `packaging/sources.lock` | The exact upstream source packages we rebuild, pinned by SHA256 |
| `packaging/targets` | Releases we build for, their container image and version suffix |
| `packaging/deb/prepare.sh` | Turns Debian's / Ubuntu's source into our backport for one release |
| `packaging/deb/build.sh` | Builds one target inside its container |
| `patches/` | Our OpenSSH patch (legacy ML-DSA names) |
| `tools/ssh-pq-migrate` | Migration tool and man page |
| `tests/upgrade/` | Stock → openssh-pq → stock upgrade test with systemd |
| `tests/legacy-names/` | Upstream 10.5 keys vs stock and patched 10.6 |

`prepare.sh` changes as little as possible and fails loudly when an edit does
not apply, instead of silently producing a package without it:

1. adds our patch to `debian/patches/series`
2. ships `ssh-pq-migrate` in `openssh-client`
3. in `openssh-server.postinst` (`configure`):
   - runs `ssh-pq-migrate --system` before anything parses `sshd_config`
   - after host keys are created, runs the **new** `sshd -t` and aborts the
     configuration if it fails, so sshd is never restarted into a config it
     rejects (on upgrades from < 9.8 the old binary even stays in place, via
     Debian's `sshd.session-split` diversion). Ubuntu's packaging stops
     sshd in `preinst`, so on that failure path the postinst starts the
     previously enabled unit again, which runs the previous binary. On
     upgrades from ≥ 9.8 (Ubuntu 26.04/26.10) there is no previous binary
     left; the message then says whether sshd is running.
4. adapts build dependencies the release lacks (`libwtmpdb-dev`,
   `libselinux-dev`, `systemd-dev`, the `installsysusers` dh sequence)
5. keeps systemd units under `/lib/systemd` on releases whose stock package
   has them there (Debian 12, Ubuntu 22.04): moving a file between `/lib` and
   `/usr/lib` across an upgrade on merged-/usr makes dpkg delete it (DEP17)
6. adds a changelog entry with our version

## Following Debian and Ubuntu

We rebuild Debian unstable's package for Debian and Ubuntu's development
series' package for Ubuntu (it carries Ubuntu's socket-activation delta).
When either publishes a new openssh (a new upstream release or a security
fix):

```sh
packaging/update-lock.sh debian   # prints new sources.lock lines
packaging/update-lock.sh ubuntu
# replace that family's lines in packaging/sources.lock
for t in $(awk '!/^#/ && NF {print $1}' packaging/targets); do
  scripts/build.sh $t && tests/upgrade/run.sh $t standard && tests/upgrade/run.sh $t broken-config
done
```

Bump the suffix in `packaging/targets` (`~pq12+1` → `~pq12+2`) when only our
changes moved and the source version did not.

**Security:** users of these packages no longer receive their distribution's
OpenSSH security updates. Watch `openssh-unix-announce`, the Debian security
tracker (`openssh`) and Ubuntu USNs, and rebuild as soon as sid / Ubuntu devel
carry the fix.

## Adding a release

Add a line to `packaging/targets`, then run the build and both upgrade test
scenarios. `prepare.sh` discovers what the release lacks by asking its apt.

## Known behaviour changes (all upstream, not ours)

- **DSA** was removed in OpenSSH 10.0. Existing `ssh_host_dsa_key` files are
  left in place but unused; configurations that enable `ssh-dss` make the
  upgrade stop before sshd is restarted (see above).
- **ML-DSA names**: OpenSSH 10.4/10.5 clients (stock Ubuntu 26.10) cannot use
  `ssh-mldsa44-ed25519` with 10.6 servers and vice versa: the algorithm was
  renamed on the wire. They fall back to classical keys. Our builds read the
  old names in files, never on the wire.
- **Fingerprints** of migrated ML-DSA keys change (the name is part of the
  hashed blob). Update SSHFP records and pinned fingerprints.

## Publishing

Tag a release: `git tag -a --cleanup=verbatim v10.6p2-pq1 && git push origin v10.6p2-pq1`.
The `packages` workflow builds and tests every target on amd64 and arm64,
then `packaging/stage.sh` stages each target's packages as `deb@<codename>`
(column 6 of `packaging/targets`). The Offworld Nexus publisher signs them
and publishes each release into its **own suite** of
`apt.offworld-nexus.app` (`bookworm`, `jammy`...), next to the
release-independent `any-distro` suite; `install.sh` adds the machine's suite
automatically. Debug symbols and `openssh-tests` are not published.

Release-specific suites need the publisher's `dist` support (Chulak
`roles/pkg-publisher`, `stage-dist.py` `--file deb@<dist>:...`). File names
must differ between suites (aptly shares one pool), which the per-release
version suffix guarantees.

Rehearse without publishing: run the workflow manually (`rehearsal` input,
default on); the stage job then runs `stage-dist.py --dry-run`.

## Enterprise Linux status

Not built yet; open questions are in the project notes:

- EL9 (9.6+), EL10 and Amazon Linux 2023 already ship OpenSSH 9.9p1 with
  ML-KEM; what they lack is ML-DSA. Fedora's 10.6 packaging requires
  OpenSSL ≥ 3.5, which they have.
- On all of them sshd uses the system crypto policy, which lists explicit
  algorithms, and no crypto-policies release (Fedora 45/rawhide included)
  knows ML-DSA for SSH. Enabling ML-DSA means overriding the policy.
- EL8 has OpenSSL 1.1.1 and an incompatible crypto-policies backend format
  (`CRYPTO_POLICY=` environment variable), so Fedora's packaging does not
  apply.
