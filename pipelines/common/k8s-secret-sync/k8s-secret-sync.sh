#!/usr/bin/env bash
# Đồng bộ một chiều các mật khẩu PostgreSQL từ OpenBao (secret flex/postgres) vào Secret postgres-secret trong k3s.
# Chạy trong container Jenkins (job infra/k8s-secret-sync), không chạy trên host.
#   APPLY=true  : tạo hoặc cập nhật Secret (chỉ các key lệch).
#   mặc định    : chỉ so sánh và báo từng key, không ghi gì vào cụm.
# Đầu vào:
#   - /run/flex-secrets/k8s_sync_vault/vault (đổi bằng K8S_SYNC_VAULT_FILE): K8S_SYNC_VAULT_URL và K8S_SYNC_VAULT_TOKEN, token chỉ đọc secret postgres.
#   - KUBECONFIG: kubeconfig của ServiceAccount jenkins-secret-sync (file credential Jenkins), chỉ có quyền trên Secret postgres-secret.
# Giá trị mật khẩu chỉ nằm trong biến shell và đi qua stdin; không bao giờ vào tham số lệnh, log hay tệp. Không bật chế độ trace của shell.
# Không đổi mật khẩu trong database và không tác động tới Pod: khởi động lại Pod và chạy postgres-bootstrap là bước riêng của người vận hành.

set -euo pipefail
umask 077

NAMESPACE="default"
SECRET="postgres-secret"
BAO_PATH="flex/data/postgres" # KV v2: mount `flex`, secret `postgres`.
TIMEOUT=20                    # Giây; áp cho mọi lệnh curl và kubectl (NFR-001: cả lần chạy dưới 5 phút).
VAULT_FILE="${K8S_SYNC_VAULT_FILE:-/run/flex-secrets/k8s_sync_vault/vault}"

# `<khoá ở OpenBao>:<key trong Secret>`; hợp đồng tên key ở specs/000044-postgres-database-deployment và specs/000052-migrate-systemdb-postgres.
KEY_MAP=(
  "admin_password:POSTGRES_PASSWORD"
  "hnx_db_password:HNX_DB_PASSWORD"
  "aspnetidentity_db_password:AUTH_DB_PASSWORD"
  "agentdb_password:AGENT_DB_PASSWORD"
  "flex_identity_db_password:FLEX_IDENTITY_DB_PASSWORD"
)

declare -A DESIRED # key Secret -> giá trị mong muốn dạng base64
declare -A STATUS  # key Secret -> chưa có Secret | thiếu key | khớp | lệch
declare -a KEYS=()
VAULT_URL="" VAULT_TOKEN="" BODY="" CURRENT="{}" EXISTS=false ERRFILE=""

die() {
  echo "LỖI: $*" >&2
  exit 1
}

k() { kubectl -n "$NAMESPACE" --request-timeout="${TIMEOUT}s" "$@"; }

# Hash phần dữ liệu của một Secret dạng JSON (không in giá trị).
data_hash() { printf '%s' "$1" | jq -S -c '.data // {}' | sha256sum | cut -d' ' -f1; }

require_tools() {
  local tool
  for tool in curl jq kubectl base64 sha256sum; do
    command -v "$tool" >/dev/null 2>&1 || die "thiếu công cụ '$tool' trong Jenkins (kubectl và jq nằm trong mounts/jenkins/Dockerfile)"
  done
  [ -n "${KUBECONFIG:-}" ] && [ -r "$KUBECONFIG" ] || die "thiếu KUBECONFIG (file credential k3s-secret-sync-kubeconfig)"
}

# Đọc URL và token từ file Docker secret; không `source` file và không in token.
load_vault_config() {
  [ -r "$VAULT_FILE" ] || die "không đọc được $VAULT_FILE (token reader k8s-sync do job common/openbao-sync tạo)"
  VAULT_URL="$(sed -n 's/^K8S_SYNC_VAULT_URL=//p' "$VAULT_FILE")"
  VAULT_TOKEN="$(sed -n 's/^K8S_SYNC_VAULT_TOKEN=//p' "$VAULT_FILE")"
  [ -n "$VAULT_URL" ] && [ -n "$VAULT_TOKEN" ] || die "$VAULT_FILE thiếu K8S_SYNC_VAULT_URL hoặc K8S_SYNC_VAULT_TOKEN"
}

check_openbao_ready() {
  local code
  code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$VAULT_URL/v1/sys/health" 2>/dev/null)" || code=000
  case "$code" in
    200) ;;
    503) die "OpenBao đang sealed; unseal rồi chạy lại (không ghi gì vào cụm)" ;;
    000) die "không kết nối được OpenBao tại $VAULT_URL (không ghi gì vào cụm)" ;;
    *) die "OpenBao chưa sẵn sàng (mã HTTP $code); không ghi gì vào cụm" ;;
  esac
}

# Đọc secret postgres vào BODY; token đi qua stdin của curl (-K -), không nằm trong tham số lệnh.
read_openbao_secret() {
  local out code
  out="$(printf 'header = "X-Vault-Token: %s"\n' "$VAULT_TOKEN" |
    curl -sS -K - --max-time "$TIMEOUT" -w '\n%{http_code}' "$VAULT_URL/v1/$BAO_PATH" 2>/dev/null)" || out=$'\n000'
  code="${out##*$'\n'}"
  BODY="${out%$'\n'*}"
  VAULT_TOKEN=""
  case "$code" in
    200) ;;
    403) die "OpenBao từ chối reader k8s-sync đọc $BAO_PATH (kiểm tra readers.list và job common/openbao-sync)" ;;
    404) die "OpenBao chưa có secret postgres ($BAO_PATH); chạy job common/openbao-sync rồi điền giá trị" ;;
    000) die "mất kết nối OpenBao khi đọc $BAO_PATH" ;;
    *) die "OpenBao trả mã HTTP $code khi đọc $BAO_PATH" ;;
  esac
  printf '%s' "$BODY" | jq -e '.data.data | type == "object"' >/dev/null 2>&1 || die "phản hồi OpenBao không có dữ liệu secret postgres"
}

# Chặn giá trị rỗng, null, giữ chỗ hoặc chứa xuống dòng trước mọi thao tác với cụm (FR-004, BR-002).
collect_desired() {
  local pair bao_key key val has_newline invalid=()
  local -a selected=("${KEY_MAP[@]}")
  if [ "${INCLUDE_FLEX_CORE:-false}" = true ]; then
    selected+=("flex_core_db_password:FLEX_CORE_DB_PASSWORD")
  fi
  for pair in "${selected[@]}"; do
    bao_key="${pair%%:*}"
    key="${pair##*:}"
    KEYS+=("$key")
    val="$(printf '%s' "$BODY" | jq -r --arg f "$bao_key" '(.data.data[$f] // empty) | tostring')"
    has_newline="$(printf '%s' "$BODY" | jq -r --arg f "$bao_key" '(.data.data[$f] // "") | tostring | test("[\r\n]")')"
    case "$val" in
      "" | null | CHANGE_ME | REPLACE_ME*) invalid+=("$key"); continue ;;
    esac
    if [ -z "${val//[[:space:]]/}" ] || [ "$has_newline" = true ]; then
      invalid+=("$key")
      continue
    fi
    DESIRED["$key"]="$(printf '%s' "$val" | base64 | tr -d '\n')"
  done
  val=""
  BODY=""
  if [ "${#invalid[@]}" -gt 0 ]; then
    local list
    list="$(IFS=,; printf '%s' "${invalid[*]}")"
    die "thiếu hoặc còn giá trị giữ chỗ: ${list//,/, } (điền giá trị thật ở OpenBao rồi chạy lại; không ghi gì vào cụm)"
  fi
}

read_cluster_secret() {
  ERRFILE="$(mktemp)"
  trap 'rm -f "$ERRFILE"' EXIT
  if CURRENT="$(k get secret "$SECRET" -o json 2>"$ERRFILE")"; then
    EXISTS=true
  elif grep -qi 'forbidden' "$ERRFILE"; then
    die "cụm từ chối ServiceAccount jenkins-secret-sync đọc Secret $SECRET (Forbidden; kiểm tra Role và RoleBinding)"
  elif grep -qiE 'not ?found' "$ERRFILE"; then
    EXISTS=false
    CURRENT="{}"
  else
    die "không kết nối được cụm k3s: $(head -c 200 "$ERRFILE")"
  fi
}

# In trạng thái từng key, không in giá trị (FR-009, AC-007).
compare_keys() {
  local key current
  for key in "${KEYS[@]}"; do
    current="$(printf '%s' "$CURRENT" | jq -r --arg k "$key" '.data[$k] // empty')"
    if [ "$EXISTS" = false ]; then
      STATUS["$key"]="chưa có Secret"
    elif [ -z "$current" ]; then
      STATUS["$key"]="thiếu key"
    elif [ "$current" = "${DESIRED[$key]}" ]; then
      STATUS["$key"]="khớp"
    else
      STATUS["$key"]="lệch"
    fi
    echo "$key: ${STATUS[$key]}"
  done
}

# Ghi Secret: tạo kèm dữ liệu nếu chưa có (không để Secret rỗng), ngược lại chỉ vá các key lệch (FR-007, FR-008).
write_secret() {
  local key pairs="" after
  for key in "${KEYS[@]}"; do
    [ "${STATUS[$key]}" = "khớp" ] && continue
    pairs+="${pairs:+,}\"$key\":\"${DESIRED[$key]}\""
  done
  if [ "$EXISTS" = true ]; then
    printf '{"data":{%s}}' "$pairs" | k patch secret "$SECRET" --type merge --patch-file /dev/stdin >/dev/null 2>"$ERRFILE" \
      || die "cụm từ chối cập nhật Secret $SECRET: $(grep -qi forbidden "$ERRFILE" && echo 'Forbidden' || echo 'lỗi kết nối hoặc API')"
  else
    printf '{"apiVersion":"v1","kind":"Secret","metadata":{"name":"%s"},"type":"Opaque","data":{%s}}' "$SECRET" "$pairs" \
      | k create -f - >/dev/null 2>"$ERRFILE" \
      || die "cụm từ chối tạo Secret $SECRET: $(grep -qi forbidden "$ERRFILE" && echo 'Forbidden' || echo 'lỗi kết nối hoặc API')"
  fi
  pairs=""
  # Đọc lại để chắc dữ liệu đã khớp (chỉ so sánh trong biến, không in).
  after="$(k get secret "$SECRET" -o json 2>/dev/null)" || die "đã ghi nhưng không đọc lại được Secret $SECRET"
  for key in "${KEYS[@]}"; do
    [ "$(printf '%s' "$after" | jq -r --arg k "$key" '.data[$k] // empty')" = "${DESIRED[$key]}" ] \
      || die "đã ghi nhưng key $key không khớp khi đọc lại"
  done
}

main() {
  local apply=false before after drift=0 key
  [ "${APPLY:-false}" = "true" ] && apply=true

  require_tools
  echo ">> Chế độ: $([ "$apply" = true ] && echo 'ghi (APPLY=true)' || echo 'chỉ kiểm tra (APPLY=false)') | Secret: $NAMESPACE/$SECRET"
  load_vault_config
  check_openbao_ready
  read_openbao_secret
  collect_desired
  read_cluster_secret
  compare_keys

  for key in "${KEYS[@]}"; do
    [ "${STATUS[$key]}" = "khớp" ] || drift=$((drift + 1))
  done

  if [ "$drift" -eq 0 ]; then
    echo "KẾT LUẬN: không đổi, Secret $SECRET đã khớp OpenBao."
    return 0
  fi
  if [ "$apply" != true ]; then
    echo "KẾT LUẬN: lệch $drift/${#KEYS[@]} key, chưa ghi gì vì APPLY=false. Bật APPLY để đồng bộ."
    return 0
  fi

  before="$EXISTS"
  write_secret
  after="$([ "$before" = true ] && echo 'đã cập nhật' || echo 'đã tạo')"
  echo "KẾT LUẬN: $after Secret $SECRET ($drift/${#KEYS[@]} key)."
  echo "NHẮC: Pod đang chạy chưa nhận Secret mới; khởi động lại Pod và chạy postgres-bootstrap là bước riêng của người vận hành."
}

# Cho phép nạp file để kiểm thử từng hàm mà không chạy main.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
