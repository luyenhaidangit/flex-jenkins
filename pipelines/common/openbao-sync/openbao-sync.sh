#!/usr/bin/env bash
# Đồng bộ khoá khai báo trong secrets.list vào OpenBao (KV v2, mount flex), tạo token reader theo readers.list rồi gia hạn các token vận hành.
# Chạy trong container Jenkins (job common/openbao-sync), gọi HTTP API của OpenBao, không SSH và không chạy gì trên host.
# Đầu vào:
#   - OPENBAO_LIST_DIR (mặc định env/mounts/openbao, bản checkout flex-environment): secrets.list, readers.list.
#   - FLEX_SECRETS_DIR (mặc định /run/flex-secrets, mount từ .secrets của flex-environment): token đồng bộ openbao_sync/token
#     (do `bao-init.sh --setup` tạo), token Jenkins jenkins_vault/casc_vault, file reader <service>_vault/vault.
#   - KUBECONFIG: kubeconfig của ServiceAccount jenkins-secret-sync, để ghi token reader external-secrets vào k3s.
# Thiếu secret thì tạo (cas=0); thiếu khoá thì patch thêm CHANGE_ME. Không ghi đè value đã có, không xoá khoá.
# Token chỉ đi qua stdin, không nằm trong tham số lệnh và không in ra log. Không bật chế độ trace của shell.
# Jenkins gọi từng bước: check, keys, readers, k3s, renew. Mã 10 báo lỗi từng mục để Jenkins vẫn chạy được các stage sau.

set -euo pipefail
umask 077

LIST_DIR="${OPENBAO_LIST_DIR:-env/mounts/openbao}"
SECRETS_DIR="${FLEX_SECRETS_DIR:-/run/flex-secrets}"
URL="http://openbao:8200" # Địa chỉ trong mạng flex_net, cũng là địa chỉ ghi vào file của reader.
MOUNT="flex"
PLACEHOLDER="CHANGE_ME"
SYNC_TOKEN_FILE="$SECRETS_DIR/openbao_sync/token"
ITEM_ERRORS=10

CODE="" BODY="" SYNC_TOKEN="" failed=0 tmp=""
trap '[ -z "$tmp" ] || rm -f "$tmp"' EXIT

die() {
  echo "LỖI: $*" >&2
  exit 1
}

error() {
  echo "LỖI $*" >&2
  failed=1
}

# api <METHOD> <đường dẫn sau /v1/> <token> [body JSON] [content-type]: đặt CODE (000 = không kết nối được) và BODY.
api() {
  local method="$1" path="$2" token="$3" out
  local -a args=(-sS -K - --connect-timeout 5 --max-time 20 -w '\n%{http_code}' -X "$method")
  [ "$#" -lt 4 ] || args+=(-H "Content-Type: ${5:-application/json}" --data-binary "$4")
  out="$(printf 'header = "X-Vault-Token: %s"\n' "$token" | curl "${args[@]}" "$URL/v1/$path" 2>/dev/null)" || out=$'\n000'
  CODE="${out##*$'\n'}"
  BODY="${out%$'\n'*}"
}
ok() { [[ "$CODE" == 2* ]]; }

# Token trong file chỉ chứa token (không khoá) hoặc ở dòng KHOÁ=token; file chưa có thì in rỗng.
file_token() { # <file> [khoá]
  [ -s "$1" ] || return 0
  if [ -n "${2:-}" ]; then sed -n "s/^$2=//p" "$1"; else cat "$1"; fi
}

# Object JSON {"khoá":"CHANGE_ME",...}; tên khoá đã được kiểm tra ký tự.
placeholders() {
  local k out=""
  for k in "$@"; do out+="${out:+,}\"$k\":\"$PLACEHOLDER\""; done
  printf '{%s}' "$out"
}

sync_keys() { # <secret> <khoá...>
  local s="$1" k existing
  shift
  local -a missing=()
  api GET "$MOUNT/metadata/$s" "$SYNC_TOKEN"
  case "$CODE" in
    200)
      api GET "$MOUNT/data/$s" "$SYNC_TOKEN"
      ok || { error "flex/$s: đọc thất bại (HTTP $CODE)."; return; }
      existing="$(printf '%s' "$BODY" | jq -r '.data.data | keys[]')"
      BODY=""
      for k in "$@"; do
        grep -qxF -- "$k" <<< "$existing" || missing+=("$k")
      done
      if [ "${#missing[@]}" -eq 0 ]; then
        echo "flex/$s: đủ khoá"
        return
      fi
      api PATCH "$MOUNT/data/$s" "$SYNC_TOKEN" "{\"data\":$(placeholders "${missing[@]}")}" application/merge-patch+json
      if ok; then
        echo "flex/$s: thêm khoá ${missing[*]} ($PLACEHOLDER, điền value thật ở UI)"
      else
        error "flex/$s: thêm khoá thất bại (thiếu quyền patch? HTTP $CODE)."
      fi
      ;;
    404)
      api POST "$MOUNT/data/$s" "$SYNC_TOKEN" "{\"options\":{\"cas\":0},\"data\":$(placeholders "$@")}"
      if ok; then
        echo "flex/$s: tạo mới với khoá $* ($PLACEHOLDER, điền value thật ở UI)"
      else
        error "flex/$s: tạo mới thất bại (HTTP $CODE)."
      fi
      ;;
    *) error "flex/$s: đọc thất bại (thiếu quyền read hoặc token sai? HTTP $CODE)." ;;
  esac
}

# Ghi file reader qua file tạm cùng thư mục rồi mv, để dừng giữa chừng không để lại file rỗng hay thiếu.
write_reader_file() { # <file> <tiền tố biến> <token> [uid:gid]
  local file="$1" var="$2" token="$3" owner="${4:-}" dir
  dir="$(dirname "$file")"
  mkdir -p -m 700 "$dir" && chmod 700 "$dir" || return 1
  tmp="$(mktemp "$dir/.vault.XXXXXX")" || return 1
  printf '%s_URL=%s\n%s_TOKEN=%s\n' "$var" "$URL" "$var" "$token" > "$tmp" || return 1
  [ -z "$owner" ] || chown "$owner" "$dir" "$tmp" || return 1
  mv -f "$tmp" "$file" || return 1
  tmp=""
}

# Policy flex-reader-<service> (ghi đè theo tên) và token chỉ đọc; token còn hợp lệ thì giữ nguyên.
sync_reader() { # <service> <secret>[,<secret>...] <file> <tiền tố biến> [uid:gid]
  local svc="$1" secrets="$2" file="$3" var="$4" owner="${5:-}" s policy="" cur token
  local -a list
  IFS=, read -ra list <<< "$secrets"
  for s in "${list[@]}"; do
    policy+="path \"$MOUNT/data/$s\" {"$'\n'"  capabilities = [\"read\"]"$'\n'"}"$'\n'
  done
  api PUT "sys/policies/acl/flex-reader-$svc" "$SYNC_TOKEN" "$(jq -cn --arg p "$policy" '{policy:$p}')"
  ok || { error "reader $svc: ghi policy thất bại (HTTP $CODE; chạy 'sudo bash scripts/openbao/bao-init.sh --setup' trên server)."; return; }

  cur="$(file_token "$file" "${var}_TOKEN")"
  if [ -n "$cur" ]; then
    api GET auth/token/lookup-self "$cur"
    case "$CODE" in
      200)
        chmod 700 "$(dirname "$file")"
        [ -z "$owner" ] || chown "$owner" "$(dirname "$file")" "$file" || { error "reader $svc: không đổi được chủ sở hữu."; return; }
        echo "reader $svc: policy đã ghi, token còn hợp lệ ($file)"
        return
        ;;
      403) ;; # Token hết hạn hoặc bị thu hồi: cấp mới.
      *) error "reader $svc: không kiểm tra được token (HTTP $CODE), giữ nguyên file."; return ;;
    esac
  fi

  api POST auth/token/create/flex-reader "$SYNC_TOKEN" "{\"policies\":[\"flex-reader-$svc\"]}"
  token=""
  ! ok || token="$(printf '%s' "$BODY" | jq -r '.auth.client_token // empty')"
  BODY=""
  [ -n "$token" ] || { error "reader $svc: tạo token thất bại (HTTP $CODE; thiếu token role flex-reader?)."; return; }
  if write_reader_file "$file" "$var" "$token" "$owner"; then
    echo "reader $svc: đã tạo policy, token và file cấu hình ($file)"
  else
    error "reader $svc: không ghi được $file."
  fi
}

# Ghi token reader external-secrets vào Secret openbao-reader (khai báo sẵn ở flex-k8s, Jenkins chỉ có get/patch). Trùng thì không ghi.
sync_k8s_secret() { # <file reader>
  local token encoded current
  local -a k=(kubectl -n external-secrets --request-timeout=10s)
  # Credential chưa điền thì nội dung không phải kubeconfig: cảnh báo, không làm job đỏ.
  if [ -z "${KUBECONFIG:-}" ] || ! grep -q '^apiVersion' "$KUBECONFIG" 2>/dev/null; then
    echo "CẢNH BÁO: chưa cấu hình quyền truy cập k3s (credential k3s-secret-sync-kubeconfig), bỏ qua Secret openbao-reader." >&2
    return
  fi
  token="$(file_token "$1" EXTERNAL_SECRETS_VAULT_TOKEN)"
  [ -n "$token" ] || { error "k3s: không có token reader external-secrets trong $1."; return; }
  encoded="$(printf '%s' "$token" | base64 | tr -d '\n')"
  current="$("${k[@]}" get secret openbao-reader -o 'jsonpath={.data.token}' 2>/dev/null)" \
    || { error "k3s: không đọc được Secret external-secrets/openbao-reader (đã Sync manifests/openbao-reader chưa?)."; return; }
  if [ "$current" = "$encoded" ]; then
    echo "k3s: Secret external-secrets/openbao-reader không đổi"
  elif printf '{"data":{"token":"%s"}}' "$encoded" | "${k[@]}" patch secret openbao-reader --type merge --patch-file /dev/stdin >/dev/null 2>&1; then
    echo "k3s: đã ghi Secret external-secrets/openbao-reader"
  else
    error "k3s: không ghi được Secret external-secrets/openbao-reader."
  fi
}

renew() { # <nhãn> <token>
  if [ -z "$2" ]; then
    echo "CẢNH BÁO: không có token $1 để gia hạn (file thiếu hoặc rỗng), bỏ qua." >&2
    return
  fi
  api POST auth/token/renew-self "$2"
  if ok; then
    echo "Token $1: đã gia hạn"
  else
    error "không gia hạn được token $1 (HTTP $CODE; hết hạn hoặc bị thu hồi thì chạy 'sudo bash scripts/openbao/bao-init.sh --setup' trên server)."
  fi
}

load_sync_token() {
  [ -s "$SYNC_TOKEN_FILE" ] || die "thiếu token đồng bộ ($SYNC_TOKEN_FILE); chạy 'sudo bash scripts/openbao/bao-init.sh --setup' trên server."
  SYNC_TOKEN="$(cat "$SYNC_TOKEN_FILE")"
}

secret_pairs() {
  local list="$LIST_DIR/secrets.list" pairs s k
  pairs="$(grep -v '^[[:space:]]*#' "$list" | awk 'NF>=2 {print $1" "$2}' | sort -u || true)"
  [ -n "$pairs" ] || die "$list không khai báo khoá nào."
  # Tên đi vào đường dẫn và JSON nên kiểm tra hết trước khi ghi bất cứ thứ gì.
  while read -r s k; do
    [[ "$s" =~ ^[A-Za-z0-9_/-]+$ && "$k" =~ ^[A-Za-z0-9_]+$ ]] || die "tên không hợp lệ trong $list: $s $k"
  done <<< "$pairs"
  printf '%s\n' "$pairs"
}

check_inputs() {
  local list="$LIST_DIR/secrets.list"
  [ -s "$list" ] || die "không thấy $list."
  load_sync_token

  api GET sys/health ""
  case "$CODE" in
    200) ;;
    503) die "OpenBao đang sealed; unseal rồi chạy lại (chưa ghi gì)." ;;
    000) die "không kết nối được OpenBao tại $URL (chưa ghi gì)." ;;
    *) die "OpenBao chưa sẵn sàng (HTTP $CODE); chưa ghi gì." ;;
  esac

  secret_pairs > /dev/null
}

sync_declared_keys() {
  local pairs
  local -a keys
  pairs="$(secret_pairs)"
  while read -r -a keys <&3; do
    sync_keys "${keys[@]}"
  done 3< <(awk '$1!=s {if (s!="") print line; s=$1; line=$1} {line=line" "$2} END {print line}' <<< "$pairs")
}

process_readers() {
  local phase="$1" readers="$LIST_DIR/readers.list" svc secrets owner var file
  [ -s "$readers" ] || return 0
  while read -r svc secrets owner <&3; do
    if ! [[ "$svc" =~ ^[a-z0-9-]+$ && "$secrets" =~ ^[A-Za-z0-9_/,-]+$ && ( -z "$owner" || "$owner" =~ ^[0-9]+:[0-9]+$ ) ]]; then
      if [ "$phase" = readers ]; then
        error "dòng không hợp lệ trong $readers: $svc $secrets $owner"
      fi
      continue
    fi
    var="$(printf '%s' "$svc" | tr 'a-z-' 'A-Z_')_VAULT"
    file="$SECRETS_DIR/${svc//-/_}_vault/vault"
    case "$phase" in
      readers) sync_reader "$svc" "$secrets" "$file" "$var" "$owner" ;;
      k3s) [ "$svc" != external-secrets ] || sync_k8s_secret "$file" ;;
      renew) renew "$svc" "$(file_token "$file" "${var}_TOKEN")" ;;
    esac
  done 3< <(grep -v '^[[:space:]]*#' "$readers" | awk 'NF>=2')
}

renew_tokens() {
  renew "đồng bộ" "$SYNC_TOKEN"
  renew "Jenkins" "$(file_token "$SECRETS_DIR/jenkins_vault/casc_vault" CASC_VAULT_TOKEN)"
  process_readers renew
}

main() {
  local phase="${1:-all}"
  case "$phase" in
    all)
      check_inputs
      sync_declared_keys
      process_readers readers
      process_readers k3s
      renew_tokens
      ;;
    check) check_inputs ;;
    keys) load_sync_token; sync_declared_keys ;;
    readers) load_sync_token; process_readers readers ;;
    k3s) process_readers k3s ;;
    renew) load_sync_token; renew_tokens ;;
    *) die "bước không hợp lệ: $phase." ;;
  esac
  if [ "$phase" != all ] && [ "$failed" != 0 ]; then
    exit "$ITEM_ERRORS"
  fi
  exit "$failed"
}

main "$@"
