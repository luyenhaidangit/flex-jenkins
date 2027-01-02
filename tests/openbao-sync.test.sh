#!/usr/bin/env bash
# Kiểm thử pipelines/common/openbao-sync/openbao-sync.sh với curl, kubectl và chown giả; không cần OpenBao hay cluster. Cần jq.
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
script="$repo/pipelines/common/openbao-sync/openbao-sync.sh"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
mkdir -p "$temp/bin"

# OpenBao giả: trạng thái nằm trong thư mục $STATE; in body rồi một dòng mã HTTP như `curl -w '\n%{http_code}'`.
cat > "$temp/bin/curl" <<'EOF'
#!/usr/bin/env bash
method=GET url="" body="" token=""
printf '%s\n' "$*" >> "$STATE/argv"
while [ "$#" -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift ;;
    --data-binary) body="$2"; shift ;;
    -K) token="$(sed -n 's/^header = "X-Vault-Token: \(.*\)"$/\1/p')"; shift ;;
    http://*) url="$1" ;;
    --max-time|--connect-timeout|-w|-H) shift ;;
  esac
  shift
done
path="${url#*/v1/}"
echo "$method $path" >> "$STATE/log"
reply() { printf '%s\n%s' "$1" "$2"; exit 0; }
if [ "$path" = sys/health ]; then
  [ "${FAKE_HEALTH:-200}" != 000 ] || { printf '\n000'; exit 7; }
  reply '{}' "${FAKE_HEALTH:-200}"
fi
if [ -n "${FAKE_FAIL_PATH:-}" ] && [ "$path" = "$FAKE_FAIL_PATH" ]; then reply '{"errors":["denied"]}' 403; fi
case "$path" in
  flex/metadata/*)
    f="$STATE/kv/$(echo "${path#flex/metadata/}" | tr / _)"
    [ -f "$f" ] && reply '{}' 200 || reply '{}' 404 ;;
  flex/data/*)
    f="$STATE/kv/$(echo "${path#flex/data/}" | tr / _)"
    case "$method" in
      GET) [ -f "$f" ] && reply "$(jq -c '{data:{data:.}}' "$f")" 200 || reply '{}' 404 ;;
      POST)
        [ "$(printf '%s' "$body" | jq -r '.options.cas')" = 0 ] && [ ! -f "$f" ] || reply '{}' 400
        printf '%s' "$body" | jq -c '.data' > "$f"; reply '{}' 200 ;;
      PATCH)
        patched="$(jq -c --argjson p "$(printf '%s' "$body" | jq -c '.data')" '. + $p' "$f")"
        printf '%s' "$patched" > "$f"; reply '{}' 200 ;;
    esac ;;
  sys/policies/acl/*) printf '%s' "$body" | jq -r '.policy' > "$STATE/policy/${path##*/}"; reply '' 204 ;;
  auth/token/create/flex-reader)
    n="tok-$(printf '%s' "$body" | jq -r '.policies[0]')-$(wc -l < "$STATE/log" | tr -d ' ')"
    : > "$STATE/tokens/$n"; reply "{\"auth\":{\"client_token\":\"$n\"}}" 200 ;;
  auth/token/lookup-self)
    [ -z "${FAKE_LOOKUP_CODE:-}" ] || reply '{}' "$FAKE_LOOKUP_CODE"
    [ -f "$STATE/tokens/$token" ] && reply '{}' 200 || reply '{}' 403 ;;
  auth/token/renew-self)
    [ -f "$STATE/tokens/$token" ] || reply '{"errors":["bad token"]}' 403
    echo "$token" >> "$STATE/renewed"; reply '{}' 200 ;;
esac
reply '{}' 404
EOF
cat > "$temp/bin/kubectl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STATE/argv"
[ -z "${FAKE_KUBE_DENY:-}" ] || { echo "Forbidden" >&2; exit 1; }
case " $* " in
  *" get secret "*) cat "$STATE/k8s_token" ;;
  *" patch secret "*) echo patch >> "$STATE/kube_writes"; cat | jq -j '.data.token' > "$STATE/k8s_token" ;;
  *) exit 1 ;;
esac
EOF
printf '#!/usr/bin/env bash\necho "$1 $(basename "$2")" >> "$STATE/chown"\n' > "$temp/bin/chown"
chmod +x "$temp/bin/"*

fail() { echo "HỎNG: $*"; [ ! -f "$STATE/out" ] || cat "$STATE/out"; exit 1; }

# Mỗi case một thư mục trạng thái mới, có sẵn token đồng bộ và token Jenkins.
setup() {
  STATE="$temp/case-$((++n))"
  export STATE
  mkdir -p "$STATE"/{kv,policy,tokens,lists,secrets/openbao_sync,secrets/jenkins_vault}
  : > "$STATE/log"; : > "$STATE/k8s_token"
  printf 'sync-token' > "$STATE/secrets/openbao_sync/token"
  printf 'CASC_VAULT_URL=http://openbao:8200\nCASC_VAULT_TOKEN=jenkins-token\n' > "$STATE/secrets/jenkins_vault/casc_vault"
  : > "$STATE/tokens/sync-token"; : > "$STATE/tokens/jenkins-token"
  printf '# chú thích\npostgres admin_password\njenkins admin_password\n' > "$STATE/lists/secrets.list"
  : > "$STATE/lists/readers.list"
  printf 'apiVersion: v1\n' > "$STATE/kubeconfig"
}
n=0
run() {
  rc=0
  PATH="$temp/bin:$PATH" OPENBAO_LIST_DIR="$STATE/lists" FLEX_SECRETS_DIR="$STATE/secrets" \
    KUBECONFIG="${TEST_KUBECONFIG-$STATE/kubeconfig}" bash "$script" "$@" > "$STATE/out" 2>&1 || rc=$?
}
writes() { grep -cE '^(POST|PATCH|PUT) (flex|sys|auth/token/create)' "$STATE/log" || true; }

# --- Khoá ---
setup
printf '{"admin_password":"real-value"}' > "$STATE/kv/postgres"
printf 'postgres new_key\nold x\n' >> "$STATE/lists/secrets.list"
printf '{"x":"keep","removed":"keep"}' > "$STATE/kv/old"
run; [ "$rc" = 0 ] || fail "chạy bình thường phải đạt (rc=$rc)"
[ "$(jq -c . "$STATE/kv/jenkins")" = '{"admin_password":"CHANGE_ME"}' ] || fail "tạo secret mới"
[ "$(jq -r .admin_password "$STATE/kv/postgres")" = real-value ] || fail "không được ghi đè"
[ "$(jq -r .new_key "$STATE/kv/postgres")" = CHANGE_ME ] || fail "patch khoá thiếu"
[ "$(jq -r .removed "$STATE/kv/old")" = keep ] || fail "không được xoá khoá"
! grep -q '^DELETE' "$STATE/log" || fail "không được DELETE"
! grep -q real-value "$STATE/out" || fail "log lộ value"

for bad in 'bad;name key' 'ok key$x'; do
  setup; echo "$bad" >> "$STATE/lists/secrets.list"; run
  [ "$rc" != 0 ] && [ "$(writes)" = 0 ] || fail "tên không hợp lệ phải dừng trước khi ghi: $bad"
done
for health in 503 000; do
  setup; FAKE_HEALTH=$health run
  [ "$rc" != 0 ] && [ "$(writes)" = 0 ] || fail "health $health không được ghi"
done
setup; : > "$STATE/lists/secrets.list"; run; [ "$rc" != 0 ] && [ "$(writes)" = 0 ] || fail "danh sách rỗng"
setup; rm "$STATE/secrets/openbao_sync/token"; run; [ "$rc" != 0 ] && grep -q 'bao-init.sh --setup' "$STATE/out" || fail "thiếu token đồng bộ"

setup; FAKE_FAIL_PATH=flex/metadata/jenkins run
[ "$rc" != 0 ] && [ -f "$STATE/kv/postgres" ] || fail "một secret lỗi vẫn làm tiếp"
grep -qx sync-token "$STATE/renewed" || fail "lỗi vẫn phải gia hạn"

# --- Reader và gia hạn ---
setup
printf 'demo-svc postgres,jenkins 1000:1000\nk8s-sync postgres\nBAD_NAME postgres\n' > "$STATE/lists/readers.list"
run; [ "$rc" != 0 ] || fail "dòng reader sai phải làm job đỏ"
vault="$STATE/secrets/demo_svc_vault/vault"
grep -q '^DEMO_SVC_VAULT_URL=http://openbao:8200$' "$vault" || fail "URL trong file reader"
grep -q '^DEMO_SVC_VAULT_TOKEN=tok-flex-reader-demo-svc-' "$vault" || fail "token trong file reader"
[ -f "$STATE/secrets/k8s_sync_vault/vault" ] || fail "reader hợp lệ khác vẫn được tạo"
grep -q 'path "flex/data/jenkins"' "$STATE/policy/flex-reader-demo-svc" || fail "policy"
[ "$(grep -c capabilities "$STATE/policy/flex-reader-k8s-sync")" = 1 ] || fail "policy chỉ đúng secret đã khai"
grep -q '^1000:1000 ' "$STATE/chown" || fail "chủ sở hữu file reader"
[ -z "$(find "$STATE/secrets" -name '.vault.*')" ] || fail "còn file tạm"
: > "$temp/probe"; chmod 600 "$temp/probe"
if [ "$(stat -c %a "$temp/probe")" = 600 ]; then
  [ "$(stat -c %a "$vault")" = 600 ] && [ "$(stat -c %a "$(dirname "$vault")")" = 700 ] || fail "quyền file"
else
  echo "BỎ QUA: hệ thống file này không hỗ trợ mode Unix."
fi
for t in sync-token jenkins-token "$(sed -n 's/^K8S_SYNC_VAULT_TOKEN=//p' "$STATE/secrets/k8s_sync_vault/vault")"; do
  grep -qx -- "$t" "$STATE/renewed" || fail "chưa gia hạn $t"
  ! grep -q -- "$t" "$STATE/out" || fail "log lộ token"
  ! grep -q -- "$t" "$STATE/argv" || fail "token nằm trong tham số lệnh"
done

# Chạy lại: giữ token hợp lệ.
before="$(cat "$vault")"
sed -i '/BAD_NAME/d' "$STATE/lists/readers.list"
run; [ "$rc" = 0 ] && [ "$(cat "$vault")" = "$before" ] || fail "token hợp lệ phải giữ nguyên"
# Không kiểm tra được token: giữ file, job đỏ.
FAKE_LOOKUP_CODE=500 run
[ "$rc" != 0 ] && [ "$(cat "$vault")" = "$before" ] || fail "lỗi lookup phải giữ file"
# Token hết hiệu lực: cấp mới.
rm "$STATE/tokens/$(sed -n 's/^DEMO_SVC_VAULT_TOKEN=//p' "$vault")"
run; [ "$rc" = 0 ] && [ "$(cat "$vault")" != "$before" ] || fail "token chết phải cấp mới"

# --- k3s ---
setup; echo 'external-secrets postgres' > "$STATE/lists/readers.list"
run; [ "$rc" = 0 ] || fail "k3s lần đầu"
token="$(sed -n 's/^EXTERNAL_SECRETS_VAULT_TOKEN=//p' "$STATE/secrets/external_secrets_vault/vault")"
[ "$(base64 -d < "$STATE/k8s_token")" = "$token" ] || fail "Secret nhận token hiện hành"
! grep -q -- "$(cat "$STATE/k8s_token")" "$STATE/argv" "$STATE/out" || fail "token mã hoá bị lộ"
run; [ "$rc" = 0 ] && [ "$(wc -l < "$STATE/kube_writes")" = 1 ] || fail "trùng thì không ghi"

for config in '' CHANGE_ME; do
  setup; echo 'external-secrets postgres' > "$STATE/lists/readers.list"
  printf '%s' "$config" > "$STATE/kubeconfig"
  run; [ "$rc" = 0 ] && grep -q 'CẢNH BÁO' "$STATE/out" && [ ! -f "$STATE/kube_writes" ] || fail "chưa cấu hình cụm chỉ cảnh báo"
done
setup; echo 'external-secrets postgres' > "$STATE/lists/readers.list"
FAKE_KUBE_DENY=1 run
[ "$rc" != 0 ] && grep -qx sync-token "$STATE/renewed" || fail "cụm từ chối thì đỏ nhưng vẫn gia hạn"

# --- Cách gọi theo stage của Jenkins ---
setup
FAKE_HEALTH=503 run check
[ "$rc" = 1 ] && [ "$(writes)" = 0 ] || fail "check phải báo lỗi dừng và không ghi khi OpenBao sealed"
printf 'bad;name key\n' >> "$STATE/lists/secrets.list"
run check
[ "$rc" = 1 ] && [ "$(writes)" = 0 ] || fail "check phải từ chối tên sai trước khi ghi"
run keys
[ "$rc" = 1 ] && [ "$(writes)" = 0 ] || fail "keys cũng phải từ chối tên sai trước khi ghi"

setup
printf 'BAD_NAME postgres\nexternal-secrets postgres\n' > "$STATE/lists/readers.list"
run check
[ "$rc" = 0 ] && [ "$(writes)" = 0 ] || fail "check thành công chỉ đọc"
FAKE_FAIL_PATH=flex/metadata/jenkins run keys
[ "$rc" = 10 ] && [ -f "$STATE/kv/postgres" ] || fail "keys báo lỗi từng mục và tiếp tục đồng bộ"
run readers
vault="$STATE/secrets/external_secrets_vault/vault"
[ "$rc" = 10 ] && [ -s "$vault" ] || fail "readers báo dòng sai và vẫn cấp token hợp lệ"
[ ! -f "$STATE/kube_writes" ] && [ ! -f "$STATE/renewed" ] || fail "readers chỉ cấp token"
FAKE_KUBE_DENY=1 run k3s
[ "$rc" = 10 ] || fail "k3s báo lỗi từng mục khi cụm từ chối"
run k3s
token="$(sed -n 's/^EXTERNAL_SECRETS_VAULT_TOKEN=//p' "$vault")"
[ "$rc" = 0 ] && [ "$(base64 -d < "$STATE/k8s_token")" = "$token" ] || fail "k3s ghi token hợp lệ"
run renew
[ "$rc" = 0 ] || fail "renew phải bỏ qua reader có dòng khai báo sai"
for t in sync-token jenkins-token "$token"; do
  grep -qx -- "$t" "$STATE/renewed" || fail "stage renew bỏ sót token"
done

echo "openbao-sync: kiểm thử đạt."
