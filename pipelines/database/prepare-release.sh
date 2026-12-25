#!/usr/bin/env bash
set -euo pipefail

trap 'code=$?; [ "$code" = 0 ] || echo "Trạng thái: chưa kết nối database. Bước tiếp theo: xem lỗi ở trên; lỗi mạng hoặc registry thì chạy lại, gói hỏng thì chạy lại database/flex-database-ci và dùng số build mới." >&2' EXIT

image_ref="$(jq -er '.imageRef' release/release.json)"
image_digest="$(jq -er '.imageDigest' release/release.json)"
commit="$(jq -er '.commit' release/release.json)"

[[ "$commit" =~ ^[a-f0-9]{40}$ ]] || { echo "Commit trong release.json không hợp lệ." >&2; exit 1; }
[[ "$image_digest" =~ ^sha256:[a-f0-9]{64}$ ]] || { echo "imageDigest trong release.json không hợp lệ." >&2; exit 1; }
[[ "$image_ref" == *"@${image_digest}" ]] || { echo "imageRef không khớp imageDigest." >&2; exit 1; }

schema_hash="$(jq -r '.schemaHash // ""' release/release.json)"
[[ "$schema_hash" =~ ^[a-f0-9]{64}$ && -n "$(jq -r '.releaseVersion // ""' release/release.json)" && -r release/schema.sql ]] \
  || { echo "Gói CI thiếu schema chuẩn." >&2; exit 1; }
printf '%s  release/schema.sql\n' "$schema_hash" | sha256sum --check --status || { echo "schema.sql không khớp release.json." >&2; exit 1; }

docker pull "$image_ref"
pulled_digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image_ref" \
  | awk -F@ -v d="$image_digest" '$2 == d { print $2; exit }')"
[[ "$pulled_digest" = "$image_digest" ]] || { echo "Digest image vừa pull không khớp release.json." >&2; exit 1; }
