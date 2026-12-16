#!/usr/bin/env bash
set -euo pipefail
digest="$(jq -er '.digest' release/release.json)"
commit="$(jq -er '.commit' release/release.json)"
[[ "$digest" =~ ^[a-f0-9]{64}$ && "$commit" =~ ^[a-f0-9]{40}$ ]]
printf '%s  release/migrations.tar\n' "$digest" | sha256sum --check --status
git -C database merge-base --is-ancestor "$commit" HEAD
git -C database checkout -q --detach "$commit"
git -C database archive "$commit" databases/flex_core/changelog databases/flex_core/verification.sql \
  | cmp -s - release/migrations.tar
