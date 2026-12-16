#!/usr/bin/env bash
set -euo pipefail
digest="$(jq -er '.digest' release/release.json)"
commit="$(jq -er '.commit' release/release.json)"
[[ "$digest" =~ ^[a-f0-9]{64}$ && "$commit" =~ ^[a-f0-9]{40}$ ]]
printf '%s  release/migrations.bundle\n' "$digest" | sha256sum --check --status
git clone -q -b jenkins-release "$PWD/release/migrations.bundle" database
[ "$(git -C database rev-parse HEAD)" = "$commit" ]
