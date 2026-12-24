#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077
export LC_ALL=C.UTF-8

mode="${DEPLOY_MODE:?}"
case "$mode" in PREVIEW|UPDATE|RECONCILE|RESUME) ;; *) exit 2 ;; esac
env_name="${DEPLOY_ENV:-dev}"
[[ "$env_name" =~ ^(dev|uat|prod)$ ]] || { printf 'LỖI: DEPLOY_ENV không hợp lệ: %s\n' "$env_name" >&2; exit 2; }
root="$PWD"
evidence="$root/evidence"
lock_dir="${JENKINS_HOME:?}/flex-database/flex_core/$env_name"
mkdir -p "$evidence" "$lock_dir"
exec 9>"$lock_dir/deploy.lock"
flock -w 120 9
source "$root/pipelines/database/state-git.sh"
state_init
state_rel="databases/flex_core/$env_name"
state="$DB_STATE_DIR/$state_rel"
mkdir -p "$state"
commit="$(jq -er '.commit' release/release.json)"
image_ref="$(jq -er '.imageRef' release/release.json)"
image_digest="$(jq -er '.imageDigest' release/release.json)"
digest="$image_digest"
image="$(jq -er '.postgresImage' release/release.json)"
[[ "$(jq -er '.ciBuild' release/release.json)" = "${RELEASE_BUILD:?}" ]]
[[ "$image_digest" =~ ^sha256:[a-f0-9]{64}$ && "$image_ref" == *"@${image_digest}" ]]
[[ "$image" =~ ^postgres:([0-9]+)\.([0-9]+)-alpine$ ]]
version_num=$((10#${BASH_REMATCH[1]} * 10000 + 10#${BASH_REMATCH[2]}))

result=failed
before=""
after=""
fingerprint=""
report() {
  local code=${1:-$?}
  trap - EXIT
  if [[ "$code" != 0 && -n "$before" ]] && declare -F history_hash >/dev/null; then
    after="$(history_hash 2>/dev/null || true)"
  fi
  jq -n --arg env "$env_name" --arg mode "$mode" --arg commit "$commit" \
    --arg digest "$digest" --arg imageRef "$image_ref" --arg ci "${RELEASE_BUILD:-}" --arg build "${BUILD_TAG:-}" \
    --arg result "$result" --arg version "$image" --arg fingerprint "$fingerprint" \
    --arg before "$before" --arg after "$after" --arg time "$(date -u +%FT%TZ)" \
    '{database:"flex_core",environment:$env,mode:$mode,commit:$commit,digest:$digest,imageDigest:$digest,imageRef:$imageRef,ciBuild:$ci,build:$build,
      result:$result,postgresImage:$version,targetIdentity:$fingerprint,historyBefore:$before,historyAfter:$after,time:$time}' \
    > "$evidence/${mode,,}.json"
  if [[ "$code" = 0 && "$result" = verified ]]; then
    cp "$evidence/${mode,,}.json" "$state/last-success.json"
    rm -f "$state/pending.json"
    if ! state_commit_and_push \
      "cd(flex_core/$env_name): verified $mode ${commit:0:12} [${BUILD_TAG:-local}]" \
      "$state_rel/last-success.json" "$state_rel/pending.json"; then
      printf 'LỖI: DB đã cập nhật và xác minh thành công nhưng không đẩy được state lên Git. Chạy lại MODE=RECONCILE với cùng CI_BUILD=%s khi GitHub khôi phục.\n' "${RELEASE_BUILD:-}" >&2
      code=1
    fi
  fi
  state_cleanup
  exit "$code"
}
trap report EXIT
die() { printf 'LỖI: %s\n' "$*" >&2; exit 1; }

host="${FLEX_DB_HOST:-}"
port="${FLEX_DB_PORT:-5432}"
[[ "$host" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ && "$port" =~ ^[0-9]{1,5}$ ]] || die "Cần cấu hình FLEX_DB_HOST và FLEX_DB_PORT hợp lệ."
# Cùng nguồn mật khẩu với bootstrap, qua reader Jenkins đang có.
source "$root/pipelines/infra/k8s-secret-sync.sh"
load_vault_config
check_openbao_ready
read_openbao_secret
DB_PASSWORD="$(jq -er '.data.data.flex_core_db_password' <<<"$BODY")"
unset BODY VAULT_TOKEN
DB_USERNAME=flex_core_migrator
[[ "${DB_USERNAME:-}" = flex_core_migrator && -n "${DB_PASSWORD:-}" && "$DB_PASSWORD" != CHANGE_ME && "$DB_PASSWORD" != REPLACE_ME* ]] \
  || die "Credential migration chưa hợp lệ."
unset PGSERVICE PGSERVICEFILE PGOPTIONS PGHOSTADDR PGSSLCERT PGSSLKEY PGSSLROOTCERT
export PGHOST="$host" PGPORT="$port" PGDATABASE=flex_core PGUSER="$DB_USERNAME" PGPASSWORD="$DB_PASSWORD"
export PGCONNECT_TIMEOUT=10 PGSSLMODE=verify-full
# Cho phép PostgreSQL cùng VPS thông qua Docker host gateway. Các đích khác dùng TLS xác thực hostname.
ssl_options=""
if [[ "$host" = host.docker.internal ]]; then
  export PGSSLMODE=disable
else
  export PGSSLROOTCERT="$JENKINS_HOME/.postgresql/root.crt"
  [ -r "$PGSSLROOTCERT" ] || die "Thiếu CA PostgreSQL trong Jenkins."
  ssl_options="&sslrootcert=/tmp/pg-root.crt"
fi
export LIQUIBASE_COMMAND_URL="jdbc:postgresql://$host:$port/flex_core?sslmode=$PGSSLMODE&connectTimeout=10$ssl_options"
export LIQUIBASE_COMMAND_USERNAME="$DB_USERNAME" LIQUIBASE_COMMAND_PASSWORD="$DB_PASSWORD"
unset DB_PASSWORD
query() { psql -w -XAt -v ON_ERROR_STOP=1 -c "$1"; }
run_liquibase_container() {
  local extra_args=()
  if [[ "$host" = host.docker.internal ]]; then
    extra_args+=(--add-host=host.docker.internal:host-gateway)
  fi
  if [[ "$PGSSLMODE" = verify-full ]]; then
    local cid
    cid="$(docker create "${extra_args[@]}" \
      --env LIQUIBASE_COMMAND_URL --env LIQUIBASE_COMMAND_USERNAME --env LIQUIBASE_COMMAND_PASSWORD \
      "$image_ref" "$@")"
    docker cp "$PGSSLROOTCERT" "$cid:/tmp/pg-root.crt"
    local rc=0
    docker start -a "$cid" || rc=$?
    docker rm -f "$cid" >/dev/null 2>&1 || true
    return "$rc"
  fi
  docker run --rm "${extra_args[@]}" \
    --env LIQUIBASE_COMMAND_URL --env LIQUIBASE_COMMAND_USERNAME --env LIQUIBASE_COMMAND_PASSWORD \
    "$image_ref" "$@"
}
db() { run_liquibase_container "$@"; }
history() {
  if [ "$(query "SELECT to_regclass('public.databasechangelog') IS NOT NULL")" = t ]; then
    query "SELECT filename || '::' || id || '::' || author FROM public.databasechangelog ORDER BY 1"
  fi
}
history_hash() {
  {
    if [ "$(query "SELECT to_regclass('public.databasechangelog') IS NOT NULL")" = t ]; then
      query "SELECT COALESCE(json_agg(x ORDER BY orderexecuted, id, author, filename)::text, '[]') FROM (SELECT id, author, filename, orderexecuted, md5sum, exectype, dateexecuted FROM public.databasechangelog) x"
    else
      printf '[]\n'
    fi
  } | sha256sum | cut -d' ' -f1
}
[[ "$(query "SELECT current_database() || ':' || current_user || ':' || current_setting('server_version_num')")" = "flex_core:flex_core_migrator:$version_num" ]] \
  || die "Tên database, role hoặc phiên bản PostgreSQL không khớp gói CI."
fingerprint="$(query "SELECT oid FROM pg_database WHERE datname = current_database()" | { printf '%s:%s/' "$host" "$port"; cat; })"
before="$(history_hash)"
pending_file="$state/pending.json"
if [ -r "$pending_file" ]; then
  [[ "$(jq -er '.targetIdentity' "$pending_file")" = "$fingerprint" ]] || die "Đích hiện tại không khớp lần cập nhật đang chờ đối soát."
fi
last="$state/last-success.json"
drift=false
if [ -r "$last" ]; then
  [[ "$(jq -er '.targetIdentity' "$last")" = "$fingerprint" ]] || die "Định danh đích đã đổi."
  previous="$(jq -er '.commit' "$last")"
  [[ "$previous" =~ ^[a-f0-9]{40}$ ]]
  [[ "$(jq -er '.historyAfter' "$last")" = "$before" ]] || drift=true
elif [[ -n "$(history)" ]]; then
  drift=true
elif [[ "$(query "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public' AND table_name NOT IN ('databasechangelog', 'databasechangeloglock')")" != 0 ]]; then
  die "Schema có dữ liệu nhưng thiếu lịch sử Liquibase. Cần đối chiếu baseline riêng."
fi

db validate
# Kiểm tra cả changeset đã áp dụng mà gói hiện tại không biết đến (chạy offline trong image bất biến).
docker run --rm "$image_ref" update-sql --url="offline:postgresql?changeLogFile=/tmp/databasechangelog.csv" > "$evidence/${mode,,}-expected.sql"
sed -n 's/^-- Changeset //p' "$evidence/${mode,,}-expected.sql" | sort -u > "$evidence/expected-changesets.txt"
history | sort -u > "$evidence/before-changesets.txt"
[ -s "$evidence/expected-changesets.txt" ] || die "Không đọc được định danh changeset trong SQL xem trước."
[ -z "$(comm -23 "$evidence/before-changesets.txt" "$evidence/expected-changesets.txt")" ] || die "Database có changeset không thuộc gói CI."
db update-sql > "$evidence/${mode,,}-preview.sql"
if [ "$mode" = PREVIEW ]; then
  result=previewed
  after="$before"
  printf 'flex_core · %s · %s\n' "$commit" "$digest"
  if [[ "$drift" = true || -f "$pending_file" ]]; then echo 'Cần đối soát trước lần cập nhật.'; fi
  exit 0
fi

[[ "$(jq -er '.historyBefore' "$evidence/preview.json")" = "$before" ]] \
  || die "Lịch sử đã đổi sau preview. Chạy lại để xem thay đổi mới."
if [ "$mode" = UPDATE ]; then
  [[ ! -e "$pending_file" && "$drift" = false ]] || die "Cần đối soát lần chạy trước."
  jq -n --arg env "$env_name" --arg commit "$commit" --arg before "$before" --arg build "${BUILD_TAG:-}" --arg identity "$fingerprint" \
    '{environment:$env,commit:$commit,historyBefore:$before,build:$build,targetIdentity:$identity}' > "$state/pending.json"
  state_commit_and_push \
    "cd(flex_core/$env_name): pending UPDATE ${commit:0:12} [${BUILD_TAG:-local}]" \
    "$state_rel/pending.json"
  db update
elif [ "$mode" = RESUME ]; then
  [[ -r "$pending_file" && "$(jq -er '.commit' "$pending_file")" = "$commit" ]] \
    || die "RESUME cần đúng gói đang chờ đối soát."
  db update
else
  if [ -r "$pending_file" ]; then
    [[ "$(jq -er '.commit' "$pending_file")" = "$commit" ]] || die "Chọn lại đúng gói của lần cập nhật đang chờ đối soát."
    if [[ "$(jq -er '.historyBefore' "$pending_file")" = "$before" ]]; then
      rm -f "$state/pending.json"
      state_commit_and_push \
        "cd(flex_core/$env_name): reconcile retry-ready ${commit:0:12} [${BUILD_TAG:-local}]" \
        "$state_rel/pending.json"
      result=retry-ready
      after="$before"
      exit 0
    fi
  fi
fi
after="$(history_hash)"
history | sort -u > "$evidence/after-changesets.txt"
cmp -s "$evidence/after-changesets.txt" "$evidence/expected-changesets.txt" \
  || die "Lịch sử sau cập nhật chưa đầy đủ. Giữ trạng thái chờ đối soát."
docker run --rm --entrypoint cat "$image_ref" /workspace/databases/flex_core/verification.sql \
  | PGOPTIONS='-c default_transaction_read_only=on' psql -w -X -v ON_ERROR_STOP=1 -f -
result=verified
