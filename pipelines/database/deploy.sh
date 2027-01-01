#!/usr/bin/env bash
set +x
set -euo pipefail
umask 077
export LC_ALL=C.UTF-8

root="$PWD"
pipeline="$root/pipelines/database"
source "$root/pipelines/common/k8s-secret-sync/k8s-secret-sync.sh"
source "$pipeline/state-git.sh"
source "$pipeline/db-container.sh"
# Khai báo sau khi nạp k8s-secret-sync.sh để mọi lỗi đều kèm hướng dẫn.
next_step="Xem log ở trên, sửa nguyên nhân rồi chạy lại PREVIEW."
explained=false
die() { explained=true; printf 'LỖI: %s\nBước tiếp theo: %s\n' "$1" "${2:-$next_step}" >&2; exit 1; }
# Lệnh lỗi ngoài die (set -e) vẫn phải có hướng dẫn.
explain_failure() {
  [ "$explained" = true ] || printf 'LỖI: Lệnh dừng ngoài dự kiến.\nBước tiếp theo: %s\n' "$next_step" >&2
}
early_exit() {
  local code=$?
  [ "$code" = 0 ] || { explain_failure; echo 'Trạng thái: chưa kết nối database.' >&2; }
  state_cleanup
  exit "$code"
}
trap early_exit EXIT

mode="${DEPLOY_MODE:-}" env_name="${DEPLOY_ENV:-dev}"
[[ "$mode" =~ ^(PREVIEW|UPDATE|RECONCILE|RESUME)$ ]] || die "DEPLOY_MODE không hợp lệ: $mode" "Chọn PREVIEW, UPDATE, RECONCILE hoặc RESUME."
[[ "$env_name" =~ ^(dev|uat|prod)$ ]] || die "DEPLOY_ENV không hợp lệ: $env_name" "Chọn dev, uat hoặc prod."

# --- Đích: mỗi môi trường có cấu hình riêng, kiểm tra xong mới được kết nối.
target_of() {
  local host="FLEX_DB_${1^^}_HOST" port="FLEX_DB_${1^^}_PORT"
  [[ -z "${!host:-}" || -z "${!port:-}" ]] || printf '%s:%s' "${!host,,}" "${!port}"
}
host_var="FLEX_DB_${env_name^^}_HOST" port_var="FLEX_DB_${env_name^^}_PORT"
host="${!host_var:-}" port="${!port_var:-}"
config_step="Khai báo $host_var và $port_var trong Compose của Jenkins (flex-environment), tạo lại Jenkins rồi chạy lại."
missing=()
[ -n "$host" ] || missing+=("$host_var")
[ -n "$port" ] || missing+=("$port_var")
[ "${#missing[@]}" = 0 ] || die "Môi trường $env_name chưa cấu hình đích: thiếu ${missing[*]}." "$config_step"
[[ "$host" =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ && "$port" =~ ^[0-9]{1,5}$ ]] || die "$host_var hoặc $port_var không hợp lệ." "$config_step"
for other in dev uat prod; do
  if [[ "$other" != "$env_name" && "$(target_of "$other")" = "$(target_of "$env_name")" ]]; then
    die "Hai môi trường $other và $env_name đang trỏ cùng đích $host:$port." "Sửa FLEX_DB_*_HOST để mỗi môi trường có database riêng."
  fi
done

evidence="$root/evidence"
lock_dir="${JENKINS_HOME:?}/flex-database/flex_core/$env_name"
mkdir -p "$evidence" "$lock_dir"
exec 9>"$lock_dir/deploy.lock"
flock -w 120 9 || die "Một lần triển khai khác đang giữ khóa của $env_name." "Chờ lần đó kết thúc rồi chạy lại."
state_init || die "Không đọc được repo trạng thái." "Kiểm tra GitHub và credential db-state-git-ssh rồi chạy lại."
state_rel="databases/flex_core/$env_name"
state="$DB_STATE_DIR/$state_rel"
mkdir -p "$state/verified"

release="$root/release/release.json"
commit="$(jq -er '.commit' "$release")"
image_ref="$(jq -er '.imageRef' "$release")"
digest="$(jq -er '.imageDigest' "$release")"
image="$(jq -er '.postgresImage' "$release")"
release_version="$(jq -er '.releaseVersion' "$release")"
ci_build="$(jq -er '.ciBuild' "$release")"
[[ "$(jq -er '.artifactVersion' "$release")" = "${ARTIFACT_VERSION:?}" ]] || die "Gói không phải bản $ARTIFACT_VERSION." "Chọn lại ARTIFACT_VERSION."
[[ "$digest" =~ ^sha256:[a-f0-9]{64}$ && "$image_ref" == *"@${digest}" ]] || die "Digest của gói không hợp lệ." "Chạy lại CI."
[[ "$image" =~ ^postgres:([0-9]+)\.([0-9]+)-alpine$ ]] || die "Phiên bản PostgreSQL của gói không hợp lệ." "Chạy lại CI."
version_num=$((10#${BASH_REMATCH[1]} * 10000 + 10#${BASH_REMATCH[2]}))
verified_rel="verified/$ARTIFACT_VERSION.json"

result=failed
before="" after="" fingerprint="" system_id="" backup='null' destructive='[]'
report() {
  local code=${1:-$?} report_file="$evidence/${mode,,}.json" tag="deployed/flex_core/$env_name/${commit:0:12}"
  trap - EXIT
  if [[ "$code" != 0 && -n "$before" ]]; then
    after="$(history_hash 2>/dev/null || true)"
  fi
  jq -n --arg env "$env_name" --arg mode "$mode" --arg commit "$commit" --arg release "$release_version" \
    --arg digest "$digest" --arg imageRef "$image_ref" --arg artifact "$ARTIFACT_VERSION" --arg ci "$ci_build" --arg build "${BUILD_TAG:-}" \
    --arg result "$result" --arg version "$image" --arg fingerprint "$fingerprint" --arg systemId "$system_id" \
    --arg requestedBy "${REQUESTED_BY:-}" --arg approvedBy "${APPROVED_BY:-}" --argjson backup "$backup" --argjson destructive "$destructive" \
    --arg before "$before" --arg after "$after" --arg time "$(date -u +%FT%TZ)" \
    '{database:"flex_core",environment:$env,mode:$mode,commit:$commit,releaseVersion:$release,artifactVersion:$artifact,digest:$digest,imageDigest:$digest,
      imageRef:$imageRef,ciBuild:$ci,build:$build,requestedBy:$requestedBy,approvedBy:$approvedBy,backup:$backup,destructiveReasons:$destructive,
      result:$result,postgresImage:$version,targetIdentity:$fingerprint,systemIdentifier:$systemId,
      historyBefore:$before,historyAfter:$after,time:$time}' > "$report_file"
  if [[ "$code" = 0 && "$result" = verified ]]; then
    cp "$report_file" "$state/last-success.json"
    cp "$report_file" "$state/$verified_rel"
    rm -f "$state/pending.json"
    if ! state_commit_and_push \
      "cd(flex_core/$env_name): verified $mode ${commit:0:12} [${BUILD_TAG:-local}]" \
      "$state_rel/last-success.json" "$state_rel/$verified_rel" "$state_rel/pending.json"; then
      printf 'LỖI: Database đã xác minh thành công nhưng không đẩy được trạng thái lên Git.\n' >&2
      code=1
    elif ! push_release_tag "$tag" "$commit"; then
      printf 'LỖI: Đã ghi mốc nhưng không đẩy được tag %s lên flex-database.\n' "$tag" >&2
      code=1
    fi
    if [ "$code" != 0 ]; then
      printf 'Bước tiếp theo: khắc phục Git rồi chạy MODE=RECONCILE với ARTIFACT_VERSION=%s; migration không chạy lại.\n' "$ARTIFACT_VERSION" >&2
    fi
  elif [ "$code" != 0 ]; then
    explain_failure
    if [ -e "$state/pending.json" ]; then
      printf 'Trạng thái: %s đang chờ đối soát, các lần UPDATE mới bị chặn.\n' "$env_name" >&2
    else
      printf 'Trạng thái: %s không có lần áp dụng nào dở dang.\n' "$env_name" >&2
    fi
  fi
  state_cleanup
  exit "$code"
}
trap report EXIT

case "$env_name" in uat) previous_env=dev ;; prod) previous_env=uat ;; *) previous_env="" ;; esac
if [[ -n "$previous_env" && ! -r "$DB_STATE_DIR/databases/flex_core/$previous_env/$verified_rel" ]]; then
  die "Bản $ARTIFACT_VERSION chưa được xác minh ở $previous_env." "Triển khai đúng bản này lên $previous_env trước."
fi
if [[ "$mode" =~ ^(RECONCILE|RESUME)$ || ( "$mode" = UPDATE && "$env_name" != dev ) ]]; then
  [ -n "${APPROVED_BY:-}" ] || die "$mode trên $env_name cần được phê duyệt." "Chạy qua job Jenkins và phê duyệt sau khi xem trước."
fi

# --- Kết nối: cùng nguồn mật khẩu với bootstrap, qua reader OpenBao của Jenkins.
load_vault_config
check_openbao_ready
read_openbao_secret
secret_key=flex_core_db_password
[ "$env_name" = dev ] || secret_key="flex_core_${env_name}_db_password"
DB_PASSWORD="$(jq -r --arg key "$secret_key" '.data.data[$key] // empty' <<<"$BODY")"
unset BODY VAULT_TOKEN
[[ -n "$DB_PASSWORD" && "$DB_PASSWORD" != CHANGE_ME && "$DB_PASSWORD" != REPLACE_ME* ]] \
  || die "OpenBao chưa có khóa $secret_key hợp lệ." "Điền khóa trong secret postgres của OpenBao rồi chạy lại."
unset PGSERVICE PGSERVICEFILE PGOPTIONS PGHOSTADDR PGSSLCERT PGSSLKEY PGSSLROOTCERT
export PGHOST="$host" PGPORT="$port" PGDATABASE=flex_core PGUSER=flex_core_migrator PGPASSWORD="$DB_PASSWORD"
export PGCONNECT_TIMEOUT=10 PGSSLMODE=verify-full
# PostgreSQL cùng VPS đi qua Docker host gateway; đích khác dùng TLS xác thực hostname.
ssl_options=""
if [[ "$host" = host.docker.internal ]]; then
  export PGSSLMODE=disable
else
  export PGSSLROOTCERT="$JENKINS_HOME/.postgresql/root.crt"
  [ -r "$PGSSLROOTCERT" ] || die "Thiếu CA PostgreSQL trong Jenkins." "Đặt chứng chỉ CA tại \$JENKINS_HOME/.postgresql/root.crt."
  ssl_options="&sslrootcert=/tmp/pg-root.crt"
fi
export LIQUIBASE_COMMAND_URL="jdbc:postgresql://$host:$port/flex_core?sslmode=$PGSSLMODE&connectTimeout=10$ssl_options"
export LIQUIBASE_COMMAND_USERNAME="$PGUSER" LIQUIBASE_COMMAND_PASSWORD="$DB_PASSWORD"
unset DB_PASSWORD
query() { psql -w -XAt -v ON_ERROR_STOP=1 -c "$1"; }
db() { db_container "$image_ref" "$@"; }
has_history() { [ "$(query "SELECT to_regclass('public.databasechangelog') IS NOT NULL")" = t ]; }
history() {
  if has_history; then
    query "SELECT filename || '::' || id || '::' || author FROM public.databasechangelog ORDER BY 1"
  fi
}
history_hash() {
  {
    if has_history; then
      query "SELECT COALESCE(json_agg(x ORDER BY orderexecuted, id, author, filename)::text, '[]') FROM (SELECT id, author, filename, orderexecuted, md5sum, exectype, dateexecuted FROM public.databasechangelog) x"
    else
      printf '[]\n'
    fi
  } | sha256sum | cut -d' ' -f1
}
# Bỏ comment, dòng trống và lệnh \restrict có giá trị ngẫu nhiên của pg_dump.
normalize_schema() { sed -E '/^(--|\\(un)?restrict )/d; /^[[:space:]]*$/d'; }

connect_step="Kiểm tra $host_var, phiên bản PostgreSQL trong flex-k8s và khóa $secret_key."
identity="$(query "SELECT current_database() || ':' || current_user || ':' || current_setting('server_version_num')")" \
  || die "Không kết nối được database $env_name." "$connect_step"
[[ "$identity" = "flex_core:flex_core_migrator:$version_num" ]] || die "Tên database, role hoặc phiên bản PostgreSQL không khớp gói CI." "$connect_step"
oid="$(query "SELECT oid FROM pg_database WHERE datname = current_database()")"
fingerprint="$host:$port/$oid"
system_id="$(query "SELECT system_identifier FROM pg_control_system()")"
for other in dev uat prod; do
  other_mark="$DB_STATE_DIR/databases/flex_core/$other/last-success.json"
  [[ "$other" != "$env_name" && -r "$other_mark" ]] || continue
  if jq -e --arg id "$system_id" --arg oid "/$oid" '.systemIdentifier == $id and (.targetIdentity | endswith($oid))' "$other_mark" >/dev/null; then
    die "$env_name đang trỏ cùng một database với $other." "Sửa $host_var để trỏ tới database riêng của $env_name."
  fi
done

before="$(history_hash)"
pending_file="$state/pending.json"
last="$state/last-success.json"
identity_step="Xác nhận database có bị thay thế không trước khi sửa mốc trong flex-database-state."
if [ -r "$pending_file" ]; then
  [[ "$(jq -er '.targetIdentity' "$pending_file")" = "$fingerprint" ]] || die "Đích hiện tại không khớp lần cập nhật đang chờ đối soát." "$identity_step"
fi
drift=false
if [ -r "$last" ]; then
  [[ "$(jq -er '.targetIdentity' "$last")" = "$fingerprint" && "$(jq -r '.systemIdentifier // ""' "$last")" =~ ^($system_id)?$ ]] \
    || die "Định danh đích đã đổi." "$identity_step"
  [[ "$(jq -er '.historyAfter' "$last")" = "$before" ]] || drift=true
elif [[ -n "$(history)" ]]; then
  drift=true
elif [[ "$(query "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public' AND table_name NOT IN ('databasechangelog', 'databasechangeloglock')")" != 0 ]]; then
  die "Schema có dữ liệu nhưng thiếu lịch sử Liquibase." "Xác định baseline riêng cho database này trước khi triển khai."
fi

# update-sql tự kiểm tra changelog và checksum. Bản offline cho biết toàn bộ changeset của gói.
docker run --rm "${container_limits[@]}" "$image_ref" update-sql --url="offline:postgresql?changeLogFile=/tmp/databasechangelog.csv" > "$evidence/${mode,,}-expected.sql"
sed -n 's/^-- Changeset //p' "$evidence/${mode,,}-expected.sql" | sort -u > "$evidence/expected-changesets.txt"
history | sort -u > "$evidence/before-changesets.txt"
[ -s "$evidence/expected-changesets.txt" ] || die "Không đọc được định danh changeset trong SQL xem trước."
[ -z "$(comm -23 "$evidence/before-changesets.txt" "$evidence/expected-changesets.txt")" ] \
  || die "Database có changeset không thuộc gói CI." "Chọn ARTIFACT_VERSION mới hơn hoặc tìm nguồn của changeset lạ."
db update-sql > "$evidence/${mode,,}-preview.sql" || die "Liquibase không tạo được SQL xem trước."
sed -n 's/^-- Changeset //p' "$evidence/${mode,,}-preview.sql" > "$evidence/${mode,,}-pending-changesets.txt"
pending_count="$(wc -l < "$evidence/${mode,,}-pending-changesets.txt")"

# Liquibase bỏ comment khỏi SQL xem trước, nên lấy lý do chấp nhận mất dữ liệu từ file gốc trong image.
if [ "$pending_count" != 0 ]; then
  # Đường dẫn trong định danh có thể là logicalFilePath (file đã đổi chỗ), nên đọc cả changelog và khớp theo author:id.
  docker run --rm "${container_limits[@]}" --workdir /workspace --entrypoint find "$image_ref" \
    databases/flex_core/changelog -name '*.sql' -exec awk 1 {} + > "$evidence/pending-source.sql"
  destructive="$(awk '
    NR == FNR { split($0, part, "::"); pending[part[3] ":" part[2]] = $0; next }
    /^--changeset[ \t]/ { current = $2 }
    /^--[ \t]*allow-destructive:/ && (current in pending) { sub(/^--[ \t]*allow-destructive:[ \t]*/, ""); print pending[current] ": " $0 }
  ' "$evidence/${mode,,}-pending-changesets.txt" "$evidence/pending-source.sql" | jq -R . | jq -cs .)"
fi

if [ "$mode" = PREVIEW ]; then
  result=previewed
  after="$before"
  printf 'Môi trường: %s\nĐích: %s:%s/flex_core\nPhiên bản: %s\nBản phát hành: %s (build CI %s)\nCommit: %s\nDigest: %s\n' \
    "$env_name" "$host" "$port" "$release_version" "$ARTIFACT_VERSION" "$ci_build" "$commit" "$digest"
  if [ "$pending_count" = 0 ]; then
    echo 'Không có gì để áp dụng.'
  else
    printf 'Sẽ chạy %s changeset:\n' "$pending_count"
    sed 's/^/  - /' "$evidence/preview-pending-changesets.txt"
    jq -r 'if length > 0 then "CẢNH BÁO: có thao tác có thể mất dữ liệu, lý do chấp nhận:", ("  - " + .[]) else empty end' <<<"$destructive"
  fi
  if [[ "$drift" = true || -f "$pending_file" ]]; then echo 'Cần RECONCILE hoặc RESUME trước lần cập nhật.'; fi
  exit 0
fi

[[ -r "$evidence/preview.json" && "$(jq -r '.historyBefore' "$evidence/preview.json")" = "$before" ]] \
  || die "Chưa có bản xem trước khớp lịch sử hiện tại." "Chạy lại job từ bước PREVIEW."
resume_step="Xem lỗi của changeset; nếu chưa có gì chạy thì RECONCILE để mở lại, nếu chạy dở thì sửa nguyên nhân rồi RESUME cùng ARTIFACT_VERSION=$ARTIFACT_VERSION."

take_backup() {
  [[ "$env_name" != dev || "${BACKUP:-false}" = true ]] || return 0
  backup="$(POSTGRES_IMAGE="$image" bash "$pipeline/backup.sh" "$JENKINS_HOME/flex-database/backups/$env_name" "${commit:0:12}")" \
    || { backup='null'; die "Bước sao lưu thất bại; database chưa thay đổi." "Xử lý lỗi sao lưu ở trên rồi chạy lại."; }
}

# Ghi dấu chờ lên Git trước khi chạy Liquibase để lần gián đoạn nào cũng đối soát được.
write_pending() { # <mã băm lịch sử trước thay đổi đầu tiên>
  jq -n --arg env "$env_name" --arg commit "$commit" --arg before "$1" --arg build "${BUILD_TAG:-}" --arg identity "$fingerprint" \
    --arg artifact "$ARTIFACT_VERSION" --arg ci "$ci_build" --arg changesets "$(sha256sum < "$evidence/expected-changesets.txt" | cut -d' ' -f1)" \
    --argjson backup "$backup" --argjson destructive "$destructive" \
    '{environment:$env,commit:$commit,artifactVersion:$artifact,ciBuild:$ci,changesetsHash:$changesets,historyBefore:$before,build:$build,
      targetIdentity:$identity,backup:$backup,destructiveReasons:$destructive}' > "$pending_file"
  state_commit_and_push "cd(flex_core/$env_name): pending $mode ${commit:0:12} [${BUILD_TAG:-local}]" "$state_rel/pending.json" && return
  [ "$mode" = RESUME ] || rm -f "$pending_file"
  die "Không ghi được trạng thái chờ lên Git; lần chạy này chưa thay đổi database." "Khắc phục GitHub rồi chạy lại."
}
# Giữ bản sao lưu trước thay đổi đầu tiên và lý do chấp nhận mất dữ liệu của lần bị gián đoạn.
inherit_pending() {
  backup="$(jq -c --argjson current "$backup" '.backup // $current' "$pending_file")"
  destructive="$(jq -c --argjson current "$destructive" '(.destructiveReasons // []) + $current | unique' "$pending_file")"
}

if [ "$mode" = UPDATE ]; then
  [[ ! -e "$pending_file" && "$drift" = false ]] || die "Cần đối soát lần chạy trước." "Chạy MODE=RECONCILE với gói của lần trước, hoặc MODE=RESUME nếu gói này là gói sửa."
  if [ "$pending_count" != 0 ]; then
    take_backup
    write_pending "$before"
    next_step="$resume_step"
    db update || die "Liquibase update thất bại."
  fi
elif [ "$mode" = RESUME ]; then
  history_before="$before"
  if [ -r "$pending_file" ]; then
    history_before="$(jq -er '.historyBefore' "$pending_file")"
    if [[ "$(jq -er '.commit' "$pending_file")" != "$commit" ]]; then
      # Gói khác chỉ được sửa tiếp khi lần trước đã chạy đủ; chạy dở thì phải hoàn tất bằng đúng gói cũ.
      [[ "$(jq -r '.changesetsHash // ""' "$pending_file")" = "$(sha256sum < "$evidence/before-changesets.txt" | cut -d' ' -f1)" ]] \
        || die "Lần cập nhật trước chưa chạy đủ changeset nên chưa nhận gói khác." "Chọn ARTIFACT_VERSION=$(jq -r '.artifactVersion // "của lần bị gián đoạn"' "$pending_file") rồi RECONCILE hoặc RESUME."
      is_descendant "$(jq -er '.commit' "$pending_file")" "$commit" \
        || die "Commit của gói sửa phải là hậu duệ của commit đang chờ đối soát." "Chạy CI cho changeset sửa trên main rồi chọn phiên bản mới."
    fi
  elif [ "$drift" = false ]; then
    die "Không có lần triển khai nào cần chạy tiếp." "Dùng MODE=UPDATE."
  fi
  take_backup
  [ ! -r "$pending_file" ] || inherit_pending
  write_pending "$history_before"
  next_step="$resume_step"
  db update || die "Liquibase update thất bại."
elif [ -r "$pending_file" ]; then
  [[ "$(jq -er '.commit' "$pending_file")" = "$commit" ]] \
    || die "Gói không khớp lần cập nhật đang chờ đối soát." "Chọn ARTIFACT_VERSION của lần cập nhật bị gián đoạn, hoặc RESUME nếu gói này là gói sửa."
  if [[ "$(jq -er '.historyBefore' "$pending_file")" = "$before" ]]; then
    rm -f "$pending_file"
    state_commit_and_push \
      "cd(flex_core/$env_name): reconcile retry-ready ${commit:0:12} [${BUILD_TAG:-local}]" \
      "$state_rel/pending.json" || die "Không cập nhật được trạng thái lên Git." "Khắc phục GitHub rồi chạy lại RECONCILE."
    result=retry-ready
    after="$before"
    echo 'Chưa có changeset nào chạy. Có thể UPDATE lại.'
    exit 0
  fi
  inherit_pending
fi

after="$(history_hash)"
history | sort -u > "$evidence/after-changesets.txt"
cmp -s "$evidence/after-changesets.txt" "$evidence/expected-changesets.txt" \
  || die "Lịch sử sau cập nhật chưa đầy đủ." "$resume_step"
# Không còn dấu chờ và lịch sử khớp mốc thì gói sửa đi theo UPDATE bình thường.
repair_mode=RESUME
[[ -e "$pending_file" || "$drift" = true ]] || repair_mode=UPDATE
repair_step="Thêm changeset sửa, chạy CI rồi MODE=$repair_mode với phiên bản mới. Nếu lệch do sửa tay thì hoàn tác và chạy RECONCILE với ARTIFACT_VERSION=$ARTIFACT_VERSION."
docker run --rm "${container_limits[@]}" --entrypoint cat "$image_ref" /workspace/databases/flex_core/verification.sql \
  | PGOPTIONS='-c default_transaction_read_only=on' psql -w -X -v ON_ERROR_STOP=1 -f - \
  || die "verification.sql không đạt." "$repair_step"
# IF NOT EXISTS có thể bỏ qua đối tượng sai định nghĩa, nên phải so schema thật với schema chuẩn của gói.
db_container "$image" pg_dump --schema-only --no-owner --no-privileges -T '*.databasechangelog' -T '*.databasechangeloglock' \
  > "$evidence/schema-actual.sql" || die "Không đọc được schema của đích."
if ! diff -u <(normalize_schema < "$root/release/schema.sql") <(normalize_schema < "$evidence/schema-actual.sql") > "$evidence/schema.diff"; then
  die "Schema của đích khác schema chuẩn của gói; xem evidence/schema.diff." "$repair_step"
fi
result=verified
