#!/usr/bin/env bash
set -euo pipefail
umask 077

pipeline_commit="$(git rev-parse HEAD)"
source_root="$PWD/database"
release_dir="$PWD/release"
state_dir="${JENKINS_HOME:?}/flex-database"
image="$(sed -nE 's/^ +image: (postgres:[0-9]+\.[0-9]+-alpine)( +#.*)?$/\1/p' platform/manifests/postgres/deployment.yaml)"
[[ "$image" =~ ^postgres:[0-9]+\.[0-9]+-alpine$ ]]
cd "$source_root"
commit="$(git rev-parse HEAD)"
last_build="$state_dir/last-ci.json"
if [ -r "$last_build" ] && [ "$(jq -r '.commit' "$last_build")" = "$commit" ] &&
   [ "$(jq -r '.postgresImage' "$last_build")" = "$image" ] &&
   [ "$(jq -r '.pipelineCommit' "$last_build")" = "$pipeline_commit" ]; then
  echo "Commit và phiên bản PostgreSQL đã được kiểm thử."
  exit 0
fi

npm ci
npm test
baseline_args=()
if [ -r "$state_dir/DEV-flex_core/last-success.json" ]; then
  baseline="$(jq -er '.commit' "$state_dir/DEV-flex_core/last-success.json")"
  [[ "$baseline" =~ ^[a-f0-9]{40}$ ]]
  git merge-base --is-ancestor "$baseline" HEAD
  baseline_args=(--baseline-ref "$baseline")
  export POSTGRES_PREVIOUS_ROOT="$WORKSPACE/previous-database"
  mkdir "$POSTGRES_PREVIOUS_ROOT"
  git archive "$baseline" databases/flex_core/changelog | tar -x -C "$POSTGRES_PREVIOUS_ROOT"
fi
bash scripts/db.sh check flex_core --offline "${baseline_args[@]}"
mkdir "$release_dir"
bash scripts/db.sh preview flex_core --offline > "$release_dir/preview.sql"

# Container PostgreSQL dùng chung network namespace để driver chỉ kết nối qua loopback.
export POSTGRES_TEST_CONTAINER="flex-db-ci-$BUILD_NUMBER"
export POSTGRES_TEST_PORT=55432
export POSTGRES_TEST_PASSWORD="$(node -e 'process.stdout.write(require("node:crypto").randomUUID())')"
export POSTGRES_PASSWORD="$POSTGRES_TEST_PASSWORD"
trap 'docker rm -f "$POSTGRES_TEST_CONTAINER" >/dev/null 2>&1 || true' EXIT
docker run -d --rm --name "$POSTGRES_TEST_CONTAINER" --network "container:$(hostname)" \
  -e POSTGRES_PASSWORD -e POSTGRES_USER=flex_test -e POSTGRES_DB=postgres "$image" \
  -c "port=$POSTGRES_TEST_PORT" -c listen_addresses=127.0.0.1 >/dev/null
for attempt in {1..45}; do
  if docker exec "$POSTGRES_TEST_CONTAINER" pg_isready -h 127.0.0.1 -p "$POSTGRES_TEST_PORT" -U flex_test >/dev/null; then break; fi
  sleep 1
done
docker exec "$POSTGRES_TEST_CONTAINER" pg_isready -h 127.0.0.1 -p "$POSTGRES_TEST_PORT" -U flex_test
npm run test:postgres
git archive "$commit" databases/flex_core/changelog databases/flex_core/verification.sql > "$release_dir/migrations.tar"
digest="$(sha256sum "$release_dir/migrations.tar" | cut -d' ' -f1)"
jq -n --arg commit "$commit" --arg image "$image" --arg digest "$digest" --arg build "$BUILD_NUMBER" --arg pipeline "$pipeline_commit" \
  '{commit:$commit,postgresImage:$image,digest:$digest,ciBuild:$build,pipelineCommit:$pipeline}' > "$release_dir/release.json"
