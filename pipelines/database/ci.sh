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
docker_cfg=""
POSTGRES_TEST_CONTAINER=""
cleanup() {
  if [ -n "${docker_cfg:-}" ]; then rm -rf -- "$docker_cfg"; fi
  if [ -n "${POSTGRES_TEST_CONTAINER:-}" ]; then docker rm -f "$POSTGRES_TEST_CONTAINER" >/dev/null 2>&1 || true; fi
  state_cleanup
}
trap cleanup EXIT
state_init
state_dir="$DB_STATE_DIR"

image="$(sed -nE 's/^ +image: (postgres:[0-9]+\.[0-9]+-alpine)( +#.*)?$/\1/p' platform/manifests/postgres/deployment.yaml)"
[[ "$image" =~ ^postgres:[0-9]+\.[0-9]+-alpine$ ]]
cd "$source_root"
commit="$(git rev-parse HEAD)"

# Thu thập các baseline cần kiểm thử từ Private Git State theo từng môi trường,
# và các ref bổ sung qua DB_BASELINE_REFS (phân tách bằng dấu phẩy hoặc khoảng trắng).
baseline_candidates=()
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

baselines=()
if [ "${#baseline_candidates[@]}" -gt 0 ]; then
  resolved_baselines=()
  for ref in "${baseline_candidates[@]}"; do
    resolved="$(git rev-parse --verify "${ref}^{commit}")"
    [[ "$resolved" =~ ^[a-f0-9]{40}$ ]]
    git merge-base --is-ancestor "$resolved" HEAD
    resolved_baselines+=("$resolved")
  done
  mapfile -t baselines < <(printf '%s\n' "${resolved_baselines[@]}" | LC_ALL=C sort -u)
fi

if [ "${#baselines[@]}" -gt 0 ]; then
  baselines_hash="$(printf '%s\n' "${baselines[@]}" | sha256sum | cut -d' ' -f1)"
  baselines_json="$(printf '%s\n' "${baselines[@]}" | jq -R . | jq -s .)"
else
  baselines_hash="none"
  baselines_json="[]"
fi

last_build="$state_dir/ci/last-ci.json"
if [ -r "$last_build" ] && [ "$(jq -r '.commit // ""' "$last_build")" = "$commit" ] &&
   [ "$(jq -r '.postgresImage // ""' "$last_build")" = "$image" ] &&
   [ "$(jq -r '.pipelineCommit // ""' "$last_build")" = "$pipeline_commit" ] &&
   [ "$(jq -r '.platformCommit // ""' "$last_build")" = "$platform_commit" ] &&
   [ "$(jq -r '.imageRepo // ""' "$last_build")" = "$image_repo" ] &&
   [ "$(jq -r '.baselinesHash // ""' "$last_build")" = "$baselines_hash" ]; then
  echo "Commit (database/pipeline/platform), image repo, phiên bản PostgreSQL và tập baseline đã được kiểm thử."
  exit 0
fi

npm ci
npm test
if [ "${#baselines[@]}" -gt 0 ]; then
  for baseline in "${baselines[@]}"; do
    echo "Kiểm tra cấu trúc và tính bất biến so với baseline: $baseline"
    bash scripts/db.sh check flex_core --offline --baseline-ref "$baseline"
  done
else
  echo "Không có baseline từ CD hoặc DB_BASELINE_REFS; kiểm tra cấu trúc không kèm --baseline-ref."
  bash scripts/db.sh check flex_core --offline
fi
mkdir "$release_dir"
bash scripts/db.sh preview flex_core --offline > "$release_dir/preview.sql"

# Container PostgreSQL dùng chung network namespace để driver chỉ kết nối qua loopback.
export POSTGRES_TEST_CONTAINER="flex-db-ci-$BUILD_NUMBER"
export POSTGRES_TEST_PORT=55432
export POSTGRES_TEST_PASSWORD="$(node -e 'process.stdout.write(require("node:crypto").randomUUID())')"
export POSTGRES_PASSWORD="$POSTGRES_TEST_PASSWORD"
docker run -d --rm --name "$POSTGRES_TEST_CONTAINER" --network "container:$(hostname)" \
  -e POSTGRES_PASSWORD -e POSTGRES_USER=flex_test -e POSTGRES_DB=postgres "$image" \
  -c "port=$POSTGRES_TEST_PORT" -c listen_addresses=127.0.0.1 >/dev/null
for attempt in {1..45}; do
  if docker exec "$POSTGRES_TEST_CONTAINER" pg_isready -h 127.0.0.1 -p "$POSTGRES_TEST_PORT" -U flex_test >/dev/null; then break; fi
  sleep 1
done
docker exec "$POSTGRES_TEST_CONTAINER" pg_isready -h 127.0.0.1 -p "$POSTGRES_TEST_PORT" -U flex_test
postgres_image_digest="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$image" \
  | awk -F@ '/@sha256:[a-f0-9]{64}$/ { print $2; exit }')"
if [ "${#baselines[@]}" -gt 0 ]; then
  for baseline in "${baselines[@]}"; do
    echo "Kiểm thử nâng cấp PostgreSQL từ baseline: $baseline"
    for test_db in flex_fresh flex_upgrade flex_seed_dev flex_seed_test; do
      docker exec -e PGPASSWORD="$POSTGRES_TEST_PASSWORD" "$POSTGRES_TEST_CONTAINER" \
        psql -h 127.0.0.1 -p "$POSTGRES_TEST_PORT" -U flex_test -d postgres -v ON_ERROR_STOP=1 \
        -c "DROP DATABASE IF EXISTS \"$test_db\" WITH (FORCE);" >/dev/null
    done
    prev_root="$WORKSPACE/previous-database-${baseline:0:12}"
    rm -rf "$prev_root"
    mkdir -p "$prev_root"
    git archive "$baseline" databases/flex_core/changelog | tar -x -C "$prev_root"
    POSTGRES_PREVIOUS_ROOT="$prev_root" npm run test:postgres
    rm -rf "$prev_root"
  done
else
  npm run test:postgres
fi

artifact_hash="$(
  find Dockerfile .dockerignore \
    databases/flex_core/changelog \
    databases/flex_core/verification.sql \
    databases/flex_core/liquibase.properties.example \
    scripts/db.sh \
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
  docker run --rm "$image_tagged" --version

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

jq -n --arg commit "$commit" --arg databaseCommit "$commit" --arg platformCommit "$platform_commit" \
  --arg image "$image" --arg postgresImageDigest "$postgres_image_digest" \
  --arg imageRepo "$image_repo" --arg imageTag "$image_tag" --arg imageRef "$image_ref" \
  --arg imageDigest "$image_digest" --arg artifactHash "$artifact_hash" \
  --arg build "$BUILD_NUMBER" --arg pipeline "$pipeline_commit" \
  --arg triggerRepo "$trigger_repo" --arg triggerCommit "$trigger_commit" \
  --arg baselinesHash "$baselines_hash" --argjson baselines "$baselines_json" \
  '{commit:$commit,databaseCommit:$databaseCommit,pipelineCommit:$pipeline,platformCommit:$platformCommit,postgresImage:$image,postgresImageDigest:$postgresImageDigest,imageRepo:$imageRepo,imageTag:$imageTag,imageRef:$imageRef,imageDigest:$imageDigest,digest:$imageDigest,artifactHash:$artifactHash,ciBuild:$build,triggerRepo:$triggerRepo,triggerCommit:$triggerCommit,baselines:$baselines,baselinesHash:$baselinesHash}' \
  > "$release_dir/release.json"

mkdir -p "$state_dir/ci"
cp "$release_dir/release.json" "$state_dir/ci/last-ci.json"
state_commit_and_push "ci(flex_core): build #${BUILD_NUMBER:-local} commit ${commit:0:12}" "ci/last-ci.json"
