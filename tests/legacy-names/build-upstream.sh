#!/bin/sh
# Build upstream OpenSSH 10.5p1, 10.6p2 and 10.6p2 + our patch into /opt (run by run.sh).
set -e
apt-get update -qq >/dev/null && apt-get install -y -qq build-essential zlib1g-dev libssl-dev patch >/dev/null
b() { # name tarball [patch]
  rm -rf /build/$1 && mkdir -p /build/$1 && tar -xzf /src/$2 -C /build/$1 --strip-components=1
  cd /build/$1; [ -n "${3:-}" ] && patch -p1 < "$3"
  ./configure -q --prefix=/opt/$1 --sysconfdir=/opt/$1/etc --with-privsep-path=/var/empty >/dev/null
  make -s -j"$(nproc)" >/dev/null 2>&1 && make -s install-nokeys >/dev/null 2>&1
  echo built $1
}
b ssh105 openssh-10.5p1.tar.gz
b ssh106 openssh-10.6p2.tar.gz
b ssh106pq openssh-10.6p2.tar.gz /patches/0001-accept-legacy-mldsa44-ed25519-names.patch
