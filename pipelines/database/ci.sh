#!/usr/bin/env bash
set -euo pipefail
umask 077

pipeline_root="$PWD"
pipeline_commit="$(git rev-parse HEAD)"
platform_commit="$(git -C platform rev-parse HEAD)"
trigger_repo="${TRIGGER_REPO:-}"
trigger_commit="${TRIGGER_COMMIT:-}"
source_root="$pipeline_root/database"
release_dir="$pipeline_root/release"
image_repo="${DB_IMAGE_REPO:?}"
[[ "$image_repo" =~ ^[a-z0-9]+([._-][a-z0-9]+)*(/[a-z0-9]+([._-][a-z0-9]+)*)+$ ]] || {
  echo "DB_IMAGE_REPO không hợp lệ: $image_repo" >&2
  exit 1
}

source "$pipeline_root/pipelines/database/state-git.sh"
source "$pipeline_root/pipelines/database/db-container.sh"
limit_current_process
docker_cfg=""
POSTGRES_TEST_CONTAINER=""
cleanup() {
  if [ -n "${docker_cfg:-}" ]; then rm -rf -- "$docker_cfg"; fi
  if [ -n "${POSTGRES_TEST_CONTAINER:-}" ]; then docker rm -f -v "$POSTGRES_TEST_CONTAINER" >/dev/null 2>&1 || true; fi
  state_cleanup
}
trap cleanup EXIT
state_init
state_dir="$DB_STATE_DIR"

image="$(sed -nE 's/^ +image: (postgres:[0-9]+\.[0-9]+-alpine)( +#.*)?$/\1/p' platform/manifests/postgres/deployment.yaml)"
[[ "$image" =~ ^postgres:[0-9]+\.[0-9]+-alpine$ ]]
cd "$source_root"
commit="$(git rev-parse HEAD)"
# Nội dung đi vào image migration: vừa tính artifactHash, vừa quyết định có tự triển khai dev.
artifact_paths=(Dockerfile .dockerignore
  databases/flex_core/changelog
  databases/flex_core/verification.sql
  databases/flex_core/liquibase.properties.example
  scripts/db.sh)
# Gọi cả khi thoát sớm, để lượt trước hỏng sau khi phát hành không làm dev bị bỏ sót.
request_dev_deploy() { # <version>
  local rc=0
  dev_deploy_needed "$1" "$source_root" "${artifact_paths[@]}" || rc=$?
  case "$rc" in
    0) mkdir -p "$release_dir"; printf '%s\n' "$1" > "$release_dir/artifact-version.txt" ;;
    1) ;;
    *) echo "LỖI: Không so được commit đang build với đỉnh main." >&2; exit "$rc" ;;
  esac
}

# JVM của Liquibase chạy ngắn nên bỏ tối ưu dài hạn để khởi động nhanh hơn.
export JAVA_OPTS="${JAVA_OPTS:--XX:TieredStopAtLevel=1 -XX:+UseSerialGC}"
phase_started=$SECONDS
phase() { echo "[thời gian] $1: $((SECONDS - phase_started))s"; phase_started=$SECONDS; }

# Tính bất biến đối chiếu với mọi lần đã triển khai (tag deployed/* do CD đẩy);
# kiểm thử nâng cấp chỉ chạy từ mốc hiện tại của từng môi trường và DB_BASELINE_REFS.
released_tags=()
baseline_candidates=()
while read -r tag; do
  env_name="$(cut -d/ -f3 <<<"$tag")"
  [ -r "$state_dir/databases/flex_core/$env_name/last-success.json" ] || {
    echo "LỖI: $env_name từng được triển khai ($tag) nhưng thiếu last-success.json trong repo state." >&2
    echo "Bước tiếp theo: khôi phục mốc bằng flex-database-deploy MODE=RECONCILE hoặc lịch sử Git của repo state." >&2
    exit 1
  }
  released_tags+=("$tag")
done < <(git tag --list 'deployed/flex_core/*')
shopt -s nullglob
for state_file in "$state_dir/databases/flex_core"/*/last-success.json; do
  [ -r "$state_file" ] || continue
  baseline_candidates+=("$(jq -er '.commit' "$state_file")")
done
shopt -u nullglob
if [ -n "${DB_BASELINE_REFS:-}" ]; then
  IFS=', ' read -r -a extra_refs <<< "$DB_BASELINE_REFS"
  for ref in "${extra_refs[@]}"; do
    [ -n "$ref" ] || continue
    baseline_candidates+=("$ref")
  done
fi

if [ "${#baseline_candidates[@]}" = 0 ]; then
  echo "LỖI: Không có mốc phát hành nào nên không kiểm được tính bất biến." >&2
  echo "Bước tiếp theo: chạy lại CI với DB_BASELINE_REFS là commit đã triển khai gần nhất." >&2
  exit 1
fi
resolved_baselines=()
for ref in "${released_tags[@]}" "${baseline_candidates[@]}"; do
  resolved="$(git rev-parse --verify "${ref}^{commit}")"
  git merge-base --is-ancestor "$resolved" HEAD || { echo "LỖI: Mốc $ref không nằm trong lịch sử của commit đang kiểm thử." >&2; exit 1; }
  resolved_baselines+=("$resolved")
done
mapfile -t immutable_commits < <(printf '%s\n' "${resolved_baselines[@]}" | LC_ALL=C sort -u)
mapfile -t baselines < <(printf '%s\n' "${resolved_baselines[@]:${#released_tags[@]}}" | LC_ALL=C sort -u)
baselines_hash="$(printf '%s\n' "${baselines[@]}" | sha256sum | cut -d' ' -f1)"
baselines_json="$(printf '%s\n' "${baselines[@]}" | jq -R . | jq -s .)"

last_build="$state_dir/ci/last-ci.json"
catalog="${JENKINS_HOME:?}/flex-database/artifacts.txt"
if [ -r "$last_build" ] && [ "$(jq -r '.commit // ""' "$last_build")" = "$commit" ] &&
   [ "$(jq -r '.postgresImage // ""' "$last_build")" = "$image" ] &&
   [ "$(jq -r '.pipelineCommit // ""' "$last_build")" = "$pipeline_commit" ] &&
   [ "$(jq -r '.platformCommit // ""' "$last_build")" = "$platform_commit" ] &&
   [ "$(jq -r '.imageRepo // ""' "$last_build")" = "$image_repo" ] &&
   [ "$(jq -r '.baselinesHash // ""' "$last_build")" = "$baselines_hash" ] &&
   [ -n "$(jq -r '.schemaHash // ""' "$last_build")" ] &&
   [ -r "$state_dir/releases/$(jq -r '.artifactVersion // "-"' "$last_build")/release.json" ]; then
  echo "Commit (database/pipeline/platform), image repo, phiên bản PostgreSQL và tập baseline đã được kiểm thử."
  echo "Dùng ARTIFACT_VERSION=$(jq -r '.artifactVersion' "$last_build") để triển khai."
  write_release_catalog "$catalog"
  request_dev_deploy "$(jq -r '.artifactVersion' "$last_build")"
  exit 0
fi

npm ci
npm test
for baseline in "${immutable_commits[@]}"; do
  node scripts/validate-structure.js --baseline-ref "$baseline"
done
phase "Quy ước và tính bất biến"
mkdir "$release_dir"
bash scripts/db.sh preview flex_core --offline > "$release_dir/preview.sql"
phase "Liquibase xem trước"

# Container PostgreSQL dùng chung network namespace để driver chỉ kết nối qua loopback.
export POSTGRES_TEST_CONTAINER="flex-db-ci-$BUILD_NUMBER"
export POSTGRES_TEST_PORT=55432
export POSTGRES_TEST_PASSWORD="$(node -e 'process.stdout.write(require("node:crypto").randomUUID())')"
export POSTGRES_PASSWORD="$POSTGRES_TEST_PASSWORD"
docker run -d --rm "${container_limits[@]}" --name "$POSTGRES_TEST_CONTAINER" --network "container:$(hostname)" \
  -e POSTGRES_PASSWORD -e POSTGRES_USER=flex_test -e POSTGRES_DB=postgres "$image" \
  -c "port=$POSTGRES_TEST_PORT" -c listen_addresses=127.0.0.1 >/dev/null
for attempt in {1..45}; do
  if docker exec "$POSTGRES_TEST_CONTAINER" pg_isready -h 127.0.0.1 -p "$POSTGRES_TEST_PORT" -U flex_test >/dev/null; then break; fi
  sleep 1
done
docker exec "$POSTGRES_TEST_CONTAINER" pg_isready -h 127.0.0.1 -p "$POSTGRES_TEST_PORT" -U flex_test
postgres_image_digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image" \
  | awk -F@ '/@sha256:[a-f0-9]{64}$/ { print $2; exit }')"
# Ca nâng cấp chạy từ từng mốc; ca tạo mới, chạy lại và ngữ cảnh chỉ cần một lần.
previous_roots=()
for baseline in "${baselines[@]}"; do
  prev_root="$WORKSPACE/previous-database-${baseline:0:12}"
  rm -rf "$prev_root"
  mkdir -p "$prev_root"
  git archive "$baseline" databases/flex_core/changelog | tar -x -C "$prev_root"
  previous_roots+=("$prev_root")
done
POSTGRES_PREVIOUS_ROOTS="$(IFS=:; printf '%s' "${previous_roots[*]}")" npm run test:postgres
rm -rf "${previous_roots[@]}"
node scripts/postgres-workspace.js schema flex_core > "$release_dir/schema.sql"
schema_hash="$(sha256sum "$release_dir/schema.sql" | cut -d' ' -f1)"
release_version="$(node -e '
  const { readIncludes, releasePath, masterName } = require("./scripts/validate-structure");
  const master = require("node:fs").readFileSync(`databases/flex_core/changelog/${masterName}`, "utf8");
  process.stdout.write(releasePath.exec(readIncludes(master).filter((item) => releasePath.test(item)).at(-1))[1]);
')"
phase "Kiểm thử PostgreSQL"

artifact_hash="$(
  find "${artifact_paths[@]}" \
    -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -d' ' -f1
)"

prev_hash=""
prev_repo=""
prev_ref=""
prev_digest=""
prev_tag=""
if [ -r "$last_build" ]; then
  prev_hash="$(jq -r '.artifactHash // ""' "$last_build")"
  prev_repo="$(jq -r '.imageRepo // ""' "$last_build")"
  prev_ref="$(jq -r '.imageRef // ""' "$last_build")"
  prev_digest="$(jq -r '.imageDigest // ""' "$last_build")"
  prev_tag="$(jq -r '.imageTag // ""' "$last_build")"
fi

if [ "$prev_hash" = "$artifact_hash" ] && [ "$prev_repo" = "$image_repo" ] &&
   [[ "$prev_digest" =~ ^sha256:[a-f0-9]{64}$ && "$prev_ref" == *"@${prev_digest}" ]]; then
  echo "Artifact không đổi (artifactHash=$artifact_hash); tái sử dụng image: $prev_ref"
  image_tag="$prev_tag"
  image_ref="$prev_ref"
  image_digest="$prev_digest"
else
  image_tag="sha-${commit:0:12}"
  image_tagged="${image_repo}:${image_tag}"
  docker build --pull -t "$image_tagged" "$source_root"
  docker run --rm "${container_limits[@]}" "$image_tagged" --version

  docker_cfg="$(mktemp -d)"
  export DOCKER_CONFIG="$docker_cfg"
  printf '%s' "${DOCKER_PASS:?}" | docker login --username "${DOCKER_USER:?}" --password-stdin >/dev/null
  docker push "$image_tagged"
  image_ref="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image_tagged" \
    | awk -v repo="${image_repo}@" 'index($0, repo) == 1 { print; exit }')"
  [[ "$image_ref" =~ ^.+@(sha256:[a-f0-9]{64})$ ]] || {
    echo "Không đọc được digest bất biến sau khi push image: $image_tagged" >&2
    exit 1
  }
  image_digest="${BASH_REMATCH[1]}"
  unset DOCKER_PASS
fi

phase "Đóng gói image"

jq -n --arg releaseVersion "$release_version" --arg schemaHash "$schema_hash" --arg commit "$commit" --arg databaseCommit "$commit" --arg platformCommit "$platform_commit" \
  --arg image "$image" --arg postgresImageDigest "$postgres_image_digest" \
  --arg imageRepo "$image_repo" --arg imageTag "$image_tag" --arg imageRef "$image_ref" \
  --arg imageDigest "$image_digest" --arg artifactHash "$artifact_hash" \
  --arg build "$BUILD_NUMBER" --arg pipeline "$pipeline_commit" \
  --arg triggerRepo "$trigger_repo" --arg triggerCommit "$trigger_commit" \
  --arg baselinesHash "$baselines_hash" --argjson baselines "$baselines_json" \
  '{releaseVersion:$releaseVersion,schemaHash:$schemaHash,commit:$commit,databaseCommit:$databaseCommit,pipelineCommit:$pipeline,platformCommit:$platformCommit,postgresImage:$image,postgresImageDigest:$postgresImageDigest,imageRepo:$imageRepo,imageTag:$imageTag,imageRef:$imageRef,imageDigest:$imageDigest,digest:$imageDigest,artifactHash:$artifactHash,ciBuild:$build,triggerRepo:$triggerRepo,triggerCommit:$triggerCommit,baselines:$baselines,baselinesHash:$baselinesHash}' \
  > "$release_dir/release.json"

published="$(publish_release "$release_dir/release.json" "$release_dir/schema.sql")"
read -r artifact_version publish_status <<<"$published"
write_release_catalog "$catalog"
echo "Bản phát hành: $artifact_version ($publish_status)"
request_dev_deploy "$artifact_version"
