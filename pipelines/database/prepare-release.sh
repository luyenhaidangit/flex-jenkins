#!/usr/bin/env bash
set -euo pipefail

trap 'code=$?; state_cleanup 2>/dev/null || true; [ "$code" = 0 ] || echo "Trạng thái: chưa kết nối database. Bước tiếp theo: xem lỗi ở trên; lỗi mạng hoặc registry thì chạy lại, bản không có hoặc hỏng thì chọn ARTIFACT_VERSION khác hoặc chạy lại database/flex-database-ci." >&2' EXIT
source pipelines/database/state-git.sh

version="${ARTIFACT_VERSION:-}"
[[ "$version" =~ ^v?[0-9]+(\.[0-9]+)*-([a-f0-9]{7})(-r[0-9]+)?$ ]] \
  || { echo "ARTIFACT_VERSION không đúng dạng <releaseVersion>-<shortSha>: $version" >&2; exit 1; }
short_sha="${BASH_REMATCH[2]}"

state_init
source_dir="$DB_STATE_DIR/releases/$version"
[[ -r "$source_dir/release.json" && -r "$source_dir/schema.sql" ]] || { echo "Không có bản phát hành $version trong repo state." >&2; exit 1; }
mkdir -p release
cp "$source_dir/release.json" "$source_dir/schema.sql" release/

artifact_version="$(jq -er '.artifactVersion' release/release.json)"
image_ref="$(jq -er '.imageRef' release/release.json)"
image_digest="$(jq -er '.imageDigest' release/release.json)"
commit="$(jq -er '.commit' release/release.json)"

[ "$artifact_version" = "$version" ] || { echo "artifactVersion trong release.json không khớp $version." >&2; exit 1; }
[[ "$commit" =~ ^[a-f0-9]{40}$ && "$commit" = "$short_sha"* ]] || { echo "commit trong release.json không khớp $version." >&2; exit 1; }
[[ "$image_digest" =~ ^sha256:[a-f0-9]{64}$ ]] || { echo "imageDigest trong release.json không hợp lệ." >&2; exit 1; }
[[ "$image_ref" == *"@${image_digest}" ]] || { echo "imageRef không khớp imageDigest." >&2; exit 1; }

schema_hash="$(jq -r '.schemaHash // ""' release/release.json)"
[[ "$schema_hash" =~ ^[a-f0-9]{64}$ && -n "$(jq -r '.releaseVersion // ""' release/release.json)" ]] \
  || { echo "Bản phát hành thiếu schema chuẩn." >&2; exit 1; }
printf '%s  release/schema.sql\n' "$schema_hash" | sha256sum --check --status || { echo "schema.sql không khớp release.json." >&2; exit 1; }

docker pull "$image_ref"
pulled_digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image_ref" \
  | awk -F@ -v d="$image_digest" '$2 == d { print $2; exit }')"
[[ "$pulled_digest" = "$image_digest" ]] || { echo "Digest image vừa pull không khớp release.json." >&2; exit 1; }
