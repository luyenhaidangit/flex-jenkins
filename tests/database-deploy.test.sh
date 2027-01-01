#!/usr/bin/env bash
# Kiểm thử deploy.sh và backup.sh bằng docker, psql, OpenBao giả và repo Git cục bộ; không chạm hạ tầng thật.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
hex="$(printf 'a%.0s' {1..64})"
export GIT_CONFIG_GLOBAL="$temp/gitconfig"
git config --file "$GIT_CONFIG_GLOBAL" user.name test
git config --file "$GIT_CONFIG_GLOBAL" user.email test@flex.local
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main

mkdir -p "$temp/bin"
cat > "$temp/bin/psql" <<'SH'
#!/usr/bin/env bash
echo "psql $PGHOST:$PGPORT" >> "$FAKE/calls"
sql="${*: -1}"
case "$sql" in
  *current_database*server_version*) echo "flex_core:flex_core_migrator:160016" ;;
  *to_regclass*) [ -s "$FAKE/history" ] && echo t || echo f ;;
  *json_agg*|*"filename ||"*) cat "$FAKE/history" ;;
  *system_identifier*) cat "$FAKE/sysid" ;;
  *"SELECT oid"*) [ -z "${FAKE_QUERY_FAIL:-}" ] || exit 1; echo 16387 ;;
  *pg_database_size*) echo "${FAKE_DB_SIZE:-8000000}" ;;
  *"count(*)"*) echo 0 ;;
  -) cat >/dev/null ;;
  *) echo "psql giả chưa hỗ trợ: $sql" >&2; exit 9 ;;
esac
SH
cat > "$temp/bin/docker" <<'SH'
#!/usr/bin/env bash
# Đích dùng TLS chạy qua create/cp/start: ghi nhớ lệnh lúc create, thực thi lúc start.
case "$1" in
  create) echo "$*" > "$FAKE/created"; echo cid; exit 0 ;;
  cp) exit 0 ;;
  start) set -- $(cat "$FAKE/created") ;;
esac
echo "docker $*" >> "$FAKE/calls"
case "$*" in
  *--url=offline*) sed 's/^/-- Changeset /' "$FAKE/package" ;;
  *pg_dump*--schema-only*) cat "$FAKE/schema" ;;
  *pg_dump*-Fc*) [ -z "${FAKE_DUMP_FAIL:-}" ] || exit 1; echo DUMP ;;
  *pg_restore*) cat >/dev/null; [ -z "${FAKE_RESTORE_FAIL:-}" ] || exit 1 ;;
  *databasechangelog*) wc -l < "$FAKE/history" ;;
  *pg_isready*|*createdb*|*"rm -f"*|*"run -d"*) ;;
  *update-sql*) grep -vxFf "$FAKE/history" "$FAKE/package" | sed 's/^/-- Changeset /' || true ;;
  *" validate") ;;
  *" update") [ -z "${FAKE_UPDATE_FAIL:-}" ] || exit 1; cp "$FAKE/package" "$FAKE/history" ;;
  *"--entrypoint find"*) cat "$FAKE/sql" ;;
  pull*) [ -z "${FAKE_PULL_FAIL:-}" ] || exit 1 ;;
  "image inspect"*) printf 'repo/db@sha256:%s\n' "$(printf 'a%.0s' {1..64})" ;;
  *verification.sql*) echo "SELECT 1;" ;;
  *) echo "docker giả chưa hỗ trợ: $*" >&2; exit 9 ;;
esac
SH
chmod +x "$temp/bin/"*

# Môi trường mới: dev đã có một changeset, gói CI có hai.
setup() {
  root="$temp/$1"
  export FAKE="$root/fake" WORKSPACE="$root/work" JENKINS_HOME="$root/jenkins"
  mkdir -p "$FAKE" "$JENKINS_HOME" "$WORKSPACE/pipelines/database" "$WORKSPACE/pipelines/common/k8s-secret-sync" "$WORKSPACE/release"
  cp "$repo"/pipelines/database/*.sh "$WORKSPACE/pipelines/database/"
  cat > "$WORKSPACE/pipelines/common/k8s-secret-sync/k8s-secret-sync.sh" <<'SH'
load_vault_config() { :; }
check_openbao_ready() { :; }
read_openbao_secret() { BODY="$FAKE_SECRETS"; }
SH
  export FAKE_SECRETS='{"data":{"data":{"flex_core_db_password":"bi-mat-dev","flex_core_uat_db_password":"bi-mat-uat"}}}'
  : > "$FAKE/calls"
  echo "7000000000000000001" > "$FAKE/sysid"
  printf 'a.sql::1::flex-team\n' > "$FAKE/history"
  printf 'a.sql::1::flex-team\nb.sql::2::flex-team\n' > "$FAKE/package"
  printf -- '--changeset flex-team:2\n-- allow-destructive: cột cũ đã ngừng dùng\nALTER TABLE a DROP COLUMN b;\n--changeset flex-team:1\n-- allow-destructive: đã chạy từ trước\n' > "$FAKE/sql"
  printf -- '-- ghi chú\n\nCREATE TABLE a ();\n' > "$FAKE/schema"
  printf 'CREATE TABLE a ();\n' > "$WORKSPACE/release/schema.sql"

  git init -q "$root/source"
  git -C "$root/source" commit -q --allow-empty -m init
  commit="$(git -C "$root/source" rev-parse HEAD)"
  git clone -q --bare "$root/source" "$root/source.git"
  git clone -q --bare "$root/source" "$root/state.git"
  export DB_STATE_REPO="$root/state.git" DB_STATE_BRANCH=main DB_STATE_PUSH_RETRIES=1 DB_SOURCE_REPO="$root/source.git"
  version="v1.1-${commit:0:7}"
  jq -n --arg c "$commit" --arg d "sha256:$hex" --arg v "$version" '{commit:$c,imageRef:("repo/db@"+$d),imageDigest:$d,
    postgresImage:"postgres:16.16-alpine",ciBuild:"7",releaseVersion:"v1.1",artifactVersion:$v}' > "$WORKSPACE/release/release.json"
  unset "${!FLEX_DB_@}" APPROVED_BY FAKE_DUMP_FAIL FAKE_RESTORE_FAIL FAKE_UPDATE_FAIL FAKE_DB_SIZE FAKE_QUERY_FAIL FAKE_PULL_FAIL
  export FLEX_DB_DEV_HOST=dev.db FLEX_DB_DEV_PORT=5432 REQUESTED_BY=nguoi-yeu-cau BACKUP=false ARTIFACT_VERSION="$version" BUILD_TAG=test-1
  mkdir -p "$JENKINS_HOME/.postgresql"; : > "$JENKINS_HOME/.postgresql/root.crt"
}
deploy() { # <env> <mode>
  (cd "$WORKSPACE" && PATH="$temp/bin:$PATH" DEPLOY_ENV="$1" DEPLOY_MODE="$2" bash pipelines/database/deploy.sh) > "$root/out" 2>&1 || return 1
  unlimited="$(grep -E '^docker (run|create)' "$FAKE/calls" | grep -v -- '--cpuset-cpus' || true)"
  [ -z "$unlimited" ] || fail "container không giới hạn CPU: $unlimited"
}
fail() { echo "LỖI TEST: $*" >&2; cat "$root/out" >&2; exit 1; }
ok() { deploy "$@" || fail "$* phải thành công"; }
rejected() { # <env> <mode> <thông báo>
  if deploy "$1" "$2"; then fail "$1 $2 phải bị từ chối"; fi
  grep -Fq -- "$3" "$root/out" || fail "thiếu thông báo: $3"
  grep -Fq 'Bước tiếp theo:' "$root/out" || fail "thiếu hướng dẫn bước tiếp theo"
}
called() { grep -Eq -- "$1" "$FAKE/calls"; }
not_called() { if called "$1"; then fail "không được gọi: $1"; fi; }
state() { git -C "$root/state.git" show "main:databases/flex_core/$1" 2>/dev/null; }
adopt() { ok dev PREVIEW; APPROVED_BY=nguoi-duyet ok dev RECONCILE; }
# Ghi sẵn dấu gói đã xác minh ở một môi trường.
mark_verified() {
  git clone -q "$root/state.git" "$root/seed"
  mkdir -p "$root/seed/databases/flex_core/$1/verified"
  echo '{}' > "$root/seed/databases/flex_core/$1/verified/$version.json"
  git -C "$root/seed" add . && git -C "$root/seed" commit -qm mark && git -C "$root/seed" push -q origin HEAD:main
}
updated=' update$'

test_target_and_state() {
unlimited="$(grep -nE 'docker (run|create) ' "$repo"/pipelines/database/*.sh | grep -v 'container_limits' || true)"
[ -z "$unlimited" ] || { echo "LỖI TEST: lệnh container không giới hạn CPU: $unlimited" >&2; exit 1; }
kept_volume="$(grep -nE 'docker rm -f' "$repo"/pipelines/database/*.sh | grep -v 'docker rm -f -v' || true)"
[ -z "$kept_volume" ] || { echo "LỖI TEST: dọn container nhưng để lại volume dữ liệu: $kept_volume" >&2; exit 1; }
grep -q '^limit_current_process' "$repo/pipelines/database/ci.sh" || { echo 'LỖI TEST: ci.sh chưa giới hạn CPU cho JVM' >&2; exit 1; }

# --- US-001: đích và xem trước
setup preview
ok dev PREVIEW
for text in 'dev.db:5432' 'v1.1' "sha256:$hex" 'b.sql::2::flex-team'; do grep -Fq "$text" "$root/out" || fail "preview thiếu $text"; done
not_called "$updated"

setup missing-target
rejected uat PREVIEW 'FLEX_DB_UAT_HOST'
not_called '^(psql|docker)'

setup missing-port
unset FLEX_DB_DEV_PORT
rejected dev PREVIEW 'thiếu FLEX_DB_DEV_PORT'
not_called '^(psql|docker)'

setup missing-secret
export FLEX_DB_PROD_HOST=prod.db FLEX_DB_PROD_PORT=5432
mark_verified uat
rejected prod PREVIEW 'flex_core_prod_db_password'
not_called '^(psql|docker)'

setup duplicate-target
export FLEX_DB_UAT_HOST=DEV.db FLEX_DB_UAT_PORT=5432
rejected uat PREVIEW 'dev và uat'
not_called '^(psql|docker)'

# --- US-001: khôi phục mốc và áp dụng
setup reconcile
cp "$FAKE/package" "$FAKE/history"
adopt
not_called "$updated"
state dev/last-success.json | jq -e '.result=="verified" and .systemIdentifier=="7000000000000000001" and .releaseVersion=="v1.1" and .approvedBy=="nguoi-duyet"' >/dev/null || fail 'mốc khôi phục sai'
state "dev/verified/$version.json" >/dev/null || fail 'thiếu dấu gói đã xác minh'
[ "$(git -C "$root/source.git" rev-parse "deployed/flex_core/dev/${commit:0:12}^{commit}")" = "$commit" ] || fail 'thiếu tag phát hành'

setup update
head -1 "$FAKE/package" > "$FAKE/next"; cp "$FAKE/package" "$FAKE/full"; cp "$FAKE/next" "$FAKE/package"
adopt
cp "$FAKE/full" "$FAKE/package"
ok dev PREVIEW; cp "$root/out" "$root/evidence-preview"; ok dev UPDATE
called "$updated" || fail 'chưa gọi update'
if state dev/pending.json >/dev/null; then fail 'pending.json phải được xóa'; fi
: > "$FAKE/calls"
ok dev PREVIEW
grep -Fq 'Không có gì để áp dụng' "$root/out" || fail 'preview lặp phải báo không có thay đổi'
ok dev UPDATE
not_called "$updated"
if grep -rq 'bi-mat' "$WORKSPACE/evidence" "$root/out"; then fail 'lộ mật khẩu'; fi

grep -Fq 'b.sql::2::flex-team: cột cũ đã ngừng dùng' "$root/evidence-preview" || fail 'preview thiếu lý do chấp nhận mất dữ liệu'
if grep -q 'đã chạy từ trước' "$root/evidence-preview"; then fail 'chỉ ghi lý do của changeset sắp chạy'; fi
[ "$(git -C "$root/state.git" show "main:databases/flex_core/dev/last-success.json" | jq -c .destructiveReasons)" = '[]' ] || fail 'lần chạy không có thay đổi không được ghi lý do'
state_log="$(git -C "$root/state.git" log -p --format= main -- databases/flex_core/dev/last-success.json)"
[[ "$state_log" = *'cột cũ đã ngừng dùng'* ]] || fail 'mốc thiếu lý do chấp nhận mất dữ liệu'

setup unexpected-errors
FAKE_QUERY_FAIL=1 rejected dev PREVIEW 'Trạng thái:'
echo '{' > "$WORKSPACE/release/release.json"
rejected dev PREVIEW 'LỖI'
setup drift
rejected dev UPDATE 'xem trước'
ok dev PREVIEW
rejected dev UPDATE 'đối soát'
not_called "$updated"

setup schema-drift
cp "$FAKE/package" "$FAKE/history"
echo 'CREATE TABLE la ();' >> "$FAKE/schema"
ok dev PREVIEW
APPROVED_BY=a rejected dev RECONCILE 'Schema'
[ -s "$WORKSPACE/evidence/schema.diff" ] || fail 'thiếu schema.diff'
if state dev/last-success.json >/dev/null; then fail 'schema lệch không được ghi mốc'; fi

setup interrupted
cp "$FAKE/package" "$FAKE/full"; head -1 "$FAKE/full" > "$FAKE/package"; adopt; cp "$FAKE/full" "$FAKE/package"
ok dev PREVIEW
FAKE_UPDATE_FAIL=1 rejected dev UPDATE 'RECONCILE'
state dev/pending.json >/dev/null || fail 'phải giữ pending.json'
ok dev PREVIEW
rejected dev UPDATE 'đối soát'
APPROVED_BY=a ok dev RECONCILE
if state dev/pending.json >/dev/null; then fail 'chưa có gì chạy thì phải mở lại'; fi

# --- Mốc định dạng cũ (thiếu artifactVersion) vẫn đối soát, chạy tiếp được
drop_artifact_version() { # <file trong databases/flex_core>
  local seed="$root/legacy"
  rm -rf "$seed"; git clone -q "$root/state.git" "$seed"
  jq 'del(.artifactVersion)' "$seed/databases/flex_core/$1" > "$seed/tmp.json"
  mv "$seed/tmp.json" "$seed/databases/flex_core/$1"
  git -C "$seed" commit -qam legacy && git -C "$seed" push -q origin HEAD:main
}
for legacy_mode in RECONCILE RESUME; do
  setup "legacy-$legacy_mode"
  cp "$FAKE/package" "$FAKE/full"; head -1 "$FAKE/full" > "$FAKE/package"; adopt; cp "$FAKE/full" "$FAKE/package"
  ok dev PREVIEW
  FAKE_UPDATE_FAIL=1 rejected dev UPDATE 'RECONCILE'
  drop_artifact_version dev/last-success.json
  drop_artifact_version dev/pending.json
  ok dev PREVIEW
  APPROVED_BY=a ok dev "$legacy_mode"
  if state dev/pending.json >/dev/null; then fail "$legacy_mode phải xóa pending.json cũ"; fi
done

setup pending-not-recorded
cp "$FAKE/package" "$FAKE/full"; head -1 "$FAKE/full" > "$FAKE/package"; adopt; cp "$FAKE/full" "$FAKE/package"
ok dev PREVIEW
mkdir -p "$root/hooks"; printf '#!/bin/sh\nexit 1\n' > "$root/hooks/pre-commit"; chmod +x "$root/hooks/pre-commit"
GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$root/hooks" rejected dev UPDATE 'Không ghi được trạng thái chờ'
not_called "$updated"

setup tag-conflict
cp "$FAKE/package" "$FAKE/history"
other="$(git -C "$root/source" commit-tree -m khac "$(git -C "$root/source" write-tree)")"
git -C "$root/source" push -q "$root/source.git" "$other:refs/tags/deployed/flex_core/dev/${commit:0:12}"
ok dev PREVIEW
APPROVED_BY=a rejected dev RECONCILE 'trỏ tới commit khác'
}

test_release_selection() {
# --- Chọn bản theo phiên bản: lấy từ state repo, kiểm tra trước khi chạm database
publish() { # <thư mục phiên bản> <bộ lọc jq>
  local seed="$root/publish"
  rm -rf "$seed"; git clone -q "$root/state.git" "$seed"
  mkdir -p "$seed/releases/$1"
  jq -n --arg c "$commit" --arg d "sha256:$hex" --arg v "$1" --arg h "$(printf 'CREATE TABLE a ();\n' | sha256sum | cut -d' ' -f1)" \
    '{commit:$c,imageRef:("repo/db@"+$d),imageDigest:$d,releaseVersion:"v1.1",schemaHash:$h,artifactVersion:$v,ciBuild:"7"}' \
    | jq "$2" > "$seed/releases/$1/release.json"
  printf 'CREATE TABLE a ();\n' > "$seed/releases/$1/schema.sql"
  git -C "$seed" add -A && git -C "$seed" commit -qm release && git -C "$seed" push -q origin HEAD:main
}
prepare() { # <phiên bản>
  rm -rf "$WORKSPACE/release"
  (cd "$WORKSPACE" && PATH="$temp/bin:$PATH" ARTIFACT_VERSION="$1" bash pipelines/database/prepare-release.sh) > "$root/out" 2>&1
}
refused() { # <phiên bản> <thông báo>
  if prepare "$1"; then fail "$1 phải bị từ chối"; fi
  grep -Fq -- "$2" "$root/out" || fail "thiếu thông báo: $2"
  grep -Fq 'Bước tiếp theo:' "$root/out" || fail 'thiếu hướng dẫn bước tiếp theo'
  not_called '^psql'
}
setup select
publish "$version" .
# docker giả cần trả digest khi inspect image.
prepare "$version" || fail 'bản hợp lệ phải lấy được'
[ "$(jq -r .artifactVersion "$WORKSPACE/release/release.json")" = "$version" ] || fail 'sai bản'
refused '7' 'không đúng dạng'
refused 'CHUA-CO-BAN-PHAT-HANH' 'không đúng dạng'
refused 'v1.1-0000000' 'Không có bản'
publish "v1.1-1111111" .
refused 'v1.1-1111111' 'commit'
publish "v1.2-${commit:0:7}" '.schemaHash=("0"*64)'
refused "v1.2-${commit:0:7}" 'schema.sql không khớp'
publish "v1.3-${commit:0:7}" '.imageRef="repo/db@sha256:khac"'
refused "v1.3-${commit:0:7}" 'imageRef'
publish "v1.4-${commit:0:7}" '.artifactVersion="v9-0000000"'
refused "v1.4-${commit:0:7}" 'artifactVersion'
FAKE_PULL_FAIL=1 refused "$version" 'Bước tiếp theo:'
}

test_promotion_and_backup() {
# --- US-004: thứ tự, phê duyệt, sao lưu
uat() { export FLEX_DB_UAT_HOST=uat.db FLEX_DB_UAT_PORT=5432; }
setup promotion
uat
rejected uat PREVIEW 'chưa được xác minh ở dev'
not_called '^psql'

setup promotion-by-version
uat
mark_verified dev
jq --arg v "$version-r2" '.artifactVersion=$v' "$WORKSPACE/release/release.json" > "$root/r2.json"
cp "$root/r2.json" "$WORKSPACE/release/release.json"; export ARTIFACT_VERSION="$version-r2"
rejected uat PREVIEW 'chưa được xác minh ở dev'

setup history-changed
cp "$FAKE/package" "$FAKE/full"; head -1 "$FAKE/full" > "$FAKE/package"; adopt; cp "$FAKE/full" "$FAKE/package"
ok dev PREVIEW
printf 'z.sql::9::flex-team\n' >> "$FAKE/history"; printf 'z.sql::9::flex-team\n' >> "$FAKE/package"
rejected dev UPDATE 'xem trước'
not_called "$updated"

setup same-cluster
cp "$FAKE/package" "$FAKE/history"; adopt; uat
rejected uat PREVIEW 'cùng một database với dev'

setup approval
cp "$FAKE/package" "$FAKE/history"; adopt; uat
echo 7000000000000000002 > "$FAKE/sysid"; : > "$FAKE/history"; : > "$FAKE/calls"
ok uat PREVIEW
rejected uat UPDATE 'phê duyệt'
APPROVED_BY=a FAKE_DUMP_FAIL=1 rejected uat UPDATE 'sao lưu'
APPROVED_BY=a FAKE_RESTORE_FAIL=1 rejected uat UPDATE 'khôi phục thử'
APPROVED_BY=a FAKE_DB_SIZE=900000000000000 rejected uat UPDATE 'chỗ trống'
not_called "$updated"
if state uat/pending.json >/dev/null; then fail 'lỗi trước khi áp dụng không được để lại pending.json'; fi
backups="$JENKINS_HOME/flex-database/backups/uat"
if compgen -G "$backups/*" >/dev/null; then fail 'sao lưu lỗi không được để lại file'; fi
for n in 1 2 3 4 5 6; do : > "$backups/2020010${n}T000000Z-aaaaaaaaaaaa.dump"; : > "$backups/2020010${n}T000000Z-aaaaaaaaaaaa.dump.sha256"; done
APPROVED_BY=nguoi-duyet ok uat UPDATE
[ "$(find "$backups" -name '*.dump' | wc -l)" = 5 ] || fail 'phải giữ đúng 5 bản sao lưu'
[ "$(find "$backups" -name '*.sha256' | wc -l)" = 5 ] || fail 'phải dọn file sha256 cũ'
file="$(state uat/last-success.json | jq -er .backup.file)"
[ "$(stat -c %a "$backups/$file")" = 600 ] || fail 'quyền file sao lưu phải là 600'
(cd "$backups" && sha256sum --check --status "$file.sha256") || fail 'sai SHA-256'
state uat/last-success.json | jq -e '.approvedBy=="nguoi-duyet" and .requestedBy=="nguoi-yeu-cau"' >/dev/null || fail 'thiếu người duyệt'
}

test_repair_release() {
setup repair-release
cp "$FAKE/package" "$FAKE/full"; head -1 "$FAKE/full" > "$FAKE/package"; adopt; cp "$FAKE/full" "$FAKE/package"
cp "$WORKSPACE/release/release.json" "$root/A.json"; cp "$FAKE/schema" "$FAKE/good"
fixed="$(git -C "$root/source" commit-tree -p HEAD -m sua "$(git -C "$root/source" write-tree)")"
git -C "$root/source" push -q "$root/source.git" "$fixed:refs/heads/main"
stray="$(git -C "$root/source" commit-tree -m la "$(git -C "$root/source" write-tree)")"
git -C "$root/source" push -q "$root/source.git" "$stray:refs/heads/stray"
use_fix() { # <số build> [commit]
  local c="${2:-$fixed}"
  export ARTIFACT_VERSION="v1.1-${c:0:7}"
  jq --arg c "$c" --arg b "$1" --arg v "$ARTIFACT_VERSION" '.commit=$c | .ciBuild=$b | .artifactVersion=$v' "$root/A.json" > "$WORKSPACE/release/release.json"
  echo 'c.sql::3::flex-team' >> "$FAKE/package"
}
use_original() { cp "$root/A.json" "$WORKSPACE/release/release.json"; cp "$FAKE/full" "$FAKE/package"; export ARTIFACT_VERSION="$version"; }

# Changeset đang chạy dở: chỉ gói cũ được chạy tiếp.
ok dev PREVIEW
FAKE_UPDATE_FAIL=1 BACKUP=true rejected dev UPDATE 'Liquibase update thất bại'
use_fix 8; ok dev PREVIEW
APPROVED_BY=a rejected dev RESUME 'chưa chạy đủ changeset'
use_original; ok dev PREVIEW
APPROVED_BY=a ok dev RECONCILE; ok dev PREVIEW

# Đã chạy đủ nhưng schema lệch: gói sửa mới hơn được chạy tiếp.
echo 'CREATE TABLE lech ();' >> "$FAKE/schema"
BACKUP=true rejected dev UPDATE 'Schema của đích khác'
grep -Fq 'MODE=RESUME' "$root/out" || fail 'phải hướng dẫn RESUME bằng gói sửa'
kept_backup="$(state dev/pending.json | jq -er .backup.file)"
use_fix 9 "$stray"; ok dev PREVIEW
APPROVED_BY=a rejected dev RESUME 'hậu duệ'
# Số build nhỏ hơn vẫn được nhận: thứ tự xét theo lịch sử commit.
use_original; use_fix 6; ok dev PREVIEW
rejected dev UPDATE 'đối soát'
rejected dev RESUME 'phê duyệt'
FAKE_UPDATE_FAIL=1 APPROVED_BY=a rejected dev RESUME 'Liquibase update thất bại'
[ "$(state dev/pending.json | jq -r .commit)" = "$fixed" ] || fail 'pending phải ghi gói sửa trước khi áp dụng'
ok dev PREVIEW
cp "$FAKE/good" "$FAKE/schema"
APPROVED_BY=a ok dev RESUME
if state dev/pending.json >/dev/null; then fail 'gói sửa đạt thì phải xóa pending'; fi
state dev/last-success.json | jq -e --arg c "$fixed" --arg f "$kept_backup" \
  '.commit==$c and .backup.file==$f and (.destructiveReasons | any(contains("cột cũ đã ngừng dùng")))' >/dev/null || fail 'mốc phải giữ bản sao lưu và lý do của lần UPDATE'
ok dev PREVIEW
APPROVED_BY=a rejected dev RESUME 'Không có lần triển khai nào cần chạy tiếp'

# Thiếu mốc và schema lệch: gói sửa cũng phải có đường đi.
setup repair-without-mark
cp "$FAKE/package" "$FAKE/history"; cp "$FAKE/schema" "$FAKE/good"; echo 'CREATE TABLE lech ();' >> "$FAKE/schema"
ok dev PREVIEW
APPROVED_BY=a rejected dev RECONCILE 'MODE=RESUME'
echo 'c.sql::3::flex-team' >> "$FAKE/package"; ok dev PREVIEW; cp "$FAKE/good" "$FAKE/schema"
APPROVED_BY=a ok dev RESUME

setup reconcile-keeps-audit
cp "$FAKE/package" "$FAKE/full"; head -1 "$FAKE/full" > "$FAKE/package"; adopt; cp "$FAKE/full" "$FAKE/package"
cp "$FAKE/schema" "$FAKE/good"; echo 'CREATE TABLE lech ();' >> "$FAKE/schema"
ok dev PREVIEW; BACKUP=true rejected dev UPDATE 'Schema'
cp "$FAKE/good" "$FAKE/schema"; ok dev PREVIEW; APPROVED_BY=a ok dev RECONCILE
state dev/last-success.json | jq -e '.backup.file != null and (.destructiveReasons | length == 1)' >/dev/null || fail 'RECONCILE làm mất bản sao lưu hoặc lý do'
}

# Mỗi ca có thư mục riêng nên các nhóm chạy song song được.
test_target_and_state & first=$!
test_promotion_and_backup & second=$!
test_repair_release & third=$!
test_release_selection & fourth=$!
status=0
wait "$first" || status=1
wait "$second" || status=1
wait "$third" || status=1
wait "$fourth" || status=1
[ "$status" = 0 ] || exit 1
echo "OK: database-deploy.test.sh passed"
