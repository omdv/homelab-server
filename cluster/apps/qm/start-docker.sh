#!/bin/sh
set -eu

# Do not silently fall back to vfs, overlay-on-overlay, or overlay-on-ZFS.
filesystem=$(stat -f -c %T /var/lib/docker)
case "$filesystem" in
  ext2/ext3|xfs) ;;
  *) echo "Unsupported QM Docker backing filesystem: $filesystem" >&2; exit 1 ;;
esac
chown 0:1000 /run/qm-docker
chmod 0770 /run/qm-docker
# Supplying 'dockerd' explicitly prevents the official entrypoint from
# adding a TCP listener. Preserve its DinD/init/iptables bootstrap.
exec /usr/local/bin/dockerd-entrypoint.sh dockerd \
  --host=unix:///run/qm-docker/docker.sock \
  --group=1000 \
  --config-file=/opt/qm-init/daemon.json
