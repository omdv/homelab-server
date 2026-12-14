#!/bin/sh
set -eu

revision=ff2f9054af2c72d5f391960db9346dc6bf683f63
agent_sha=e3c27de02390c170cdb9d9dce357fd25cbb7164366593321f477d43aed8f8ba3
base=ghcr.io/yc-software/qm/sandbox-base:ff2f9054af2c72d5f391960db9346dc6bf683f63@sha256:7c5d764fbfb36b702184c79103de3e0e45f0c15005ea29b2ba2c60fd2fedb80b
runner=docker.io/library/node:24-bookworm@sha256:2eff7bfe375e165896a9398f15ec98647a1882909c9fb31fca16dd3e1dfe3624
image="qm-sandbox-local:$revision"
build_hash=$(cat /opt/qm-init/sandbox.Dockerfile; printf '%s\n' "$agent_sha")
build_hash=$(printf '%s' "$build_hash" | sha256sum | cut -d ' ' -f 1)

# The upstream Docker publish provider hard-codes node:24. Seed that local
# tag from an immutable image so it never needs to fetch a moving tag.
if ! docker image inspect "$runner" >/dev/null 2>&1; then
  docker pull "$runner"
fi
docker tag "$runner" node:24

current=$(docker image inspect --format '{{ index .Config.Labels "homelab.qm.build" }}' "$image" 2>/dev/null || true)
if [ "$current" = "$build_hash" ]; then
  exit 0
fi
if ! docker image inspect "$base" >/dev/null 2>&1; then
  docker pull "$base"
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT HUP INT TERM
wget -q -O "$work/agent.mjs" "https://raw.githubusercontent.com/yc-software/qm/$revision/cli/templates/aws/microvm-agent/agent.mjs"
printf '%s  %s\n' "$agent_sha" "$work/agent.mjs" | sha256sum -c -
cp /opt/qm-init/sandbox.Dockerfile "$work/Dockerfile"
docker build --network=none --pull=false \
  --label "homelab.qm.build=$build_hash" \
  --label "org.opencontainers.image.revision=$revision" \
  --tag "$image" "$work"
