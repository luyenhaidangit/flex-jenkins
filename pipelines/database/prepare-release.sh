#!/usr/bin/env bash
set -euo pipefail

image_ref="$(jq -er '.imageRef' release/release.json)"
image_digest="$(jq -er '.imageDigest' release/release.json)"
commit="$(jq -er '.commit' release/release.json)"

[[ "$commit" =~ ^[a-f0-9]{40}$ ]] || { echo "Commit trong release.json không hợp lệ." >&2; exit 1; }
[[ "$image_digest" =~ ^sha256:[a-f0-9]{64}$ ]] || { echo "imageDigest trong release.json không hợp lệ." >&2; exit 1; }
[[ "$image_ref" == *"@${image_digest}" ]] || { echo "imageRef không khớp imageDigest." >&2; exit 1; }

docker pull "$image_ref"
pulled_digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image_ref" \
  | awk -F@ -v d="$image_digest" '$2 == d { print $2; exit }')"
[[ "$pulled_digest" = "$image_digest" ]] || { echo "Digest image vừa pull không khớp release.json." >&2; exit 1; }
