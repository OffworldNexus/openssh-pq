# Installing openssh-pq

openssh-pq replaces your distribution's OpenSSH packages with OpenSSH 10.6
(post-quantum key exchange and ML-DSA keys). Supported releases: Debian 12
and 13, Ubuntu 22.04, 24.04, 26.04 and 26.10. Each release has its own build,
published in its own suite of the Offworld Nexus apt repository.

Before upgrading a server you only reach over SSH, keep a second session
open until you have checked that you can log in again.

## Debian / Ubuntu

```sh
curl -fsSL https://offworld-nexus.app/install.sh | sudo sh
sudo apt upgrade        # replaces openssh-server, openssh-client, ...
```

`install.sh` detects your release and adds its suite next to `any-distro`.
Manual setup, for people who read before they pipe (replace `bookworm` with
your release: `trixie`, `jammy`, `noble`, `resolute` or `stonking`):

```sh
sudo install -d -m 0755 /etc/apt/keyrings
sudo curl -fsSL https://apt.offworld-nexus.app/keyring.gpg \
  -o /etc/apt/keyrings/offworld-nexus.gpg
sudo cp /dev/stdin /etc/apt/sources.list.d/offworld-nexus.sources <<'EOF'
Types: deb
URIs: https://apt.offworld-nexus.app
Suites: any-distro bookworm
Components: main
Signed-By: /etc/apt/keyrings/offworld-nexus.gpg
EOF
sudo apt-get update
sudo apt upgrade
```

Use `apt upgrade` (or `apt-get --with-new-pkgs upgrade`): OpenSSH 10 adds a
new `openssh-common` package, which plain `apt-get upgrade` holds back.

## What the upgrade does

- keeps your configuration, host keys, systemd units (including Ubuntu's
  socket activation) and ports
- creates `/etc/ssh/ssh_host_mldsa44_ed25519_key` (unless `sshd_config`
  lists `HostKey` lines; then add one)
- renames OpenSSH 10.4/10.5 experimental ML-DSA names in `/etc/ssh`
  (Ubuntu 26.10), keeping `*.pre-pq-migrate` backups
- if OpenSSH 10.6 rejects your configuration (for example `ssh-dss`, removed
  in OpenSSH 10.0), stops before restarting sshd and tells you what to fix;
  then run `sudo dpkg --configure -a`

## Post-quantum user keys

```sh
ssh-keygen -t mldsa44-ed25519
ssh-copy-id -i ~/.ssh/id_mldsa44_ed25519 host
```

Keys made with OpenSSH 10.4/10.5: run `ssh-pq-migrate` (see
`man ssh-pq-migrate`).

## Going back

```sh
sudo rm /etc/apt/sources.list.d/offworld-nexus.sources && sudo apt-get update
apt-cache policy openssh-server     # pick your release's version
sudo apt install --allow-downgrades openssh-server=<version> openssh-client=<version> \
  openssh-sftp-server=<version>
```

On Ubuntu 26.10, restore `*.pre-pq-migrate` files in `/etc/ssh` first.
