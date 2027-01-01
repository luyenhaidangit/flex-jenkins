#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
script="$repo/shared/host-runner/run-on-host.sh"
liquibase_script="$repo/pipelines/common/install-tools/liquibase/liquibase-actions.sh"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
export SSH_CAPTURE="$temp/ssh"
export HOST_OPS_HOST=fixture.test HOST_OPS_PORT=22 HOST_OPS_USER=flex-ops
export HOST_OPS_KEY="$temp/key" HOST_OPS_KNOWN_HOST='ssh-ed25519 fixture-key'
cat > "$temp/ssh-command" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$SSH_CAPTURE"
if [ "${*: -1}" = install-liquibase ] || [ "${*: -3}" = "bash -s --" ]; then cat > "$SSH_CAPTURE.stdin"; fi
exit "${SSH_CODE:-0}"
EOF
mkdir "$temp/bin"
install -m 755 "$temp/ssh-command" "$temp/bin/ssh"
export PATH="$temp/bin:$PATH"

for service in 'bad service' '--help' 'x;echo-no'; do
  if bash "$script" compose-deploy "$service" PULL_IMAGE >"$temp/log" 2>&1; then exit 1; fi
  [ ! -e "$SSH_CAPTURE" ]
done
if bash "$script" compose-deploy portainer WRONG >"$temp/log" 2>&1; then exit 1; fi
if bash "$script" compose-deploy portainer PULL_IMAGE extra >"$temp/log" 2>&1; then exit 1; fi
[ ! -e "$SSH_CAPTURE" ]
bash "$script" compose-deploy portainer PULL_IMAGE >"$temp/log" 2>&1
grep -Fxq 'StrictHostKeyChecking=yes' "$SSH_CAPTURE"
grep -Fxq '/usr/local/sbin/flex-host-transaction' "$SSH_CAPTURE"
grep -Fxq 'portainer' "$SSH_CAPTURE"
if grep -q 'fixture-key' "$temp/log"; then exit 1; fi
rm -f "$SSH_CAPTURE"
if bash "$liquibase_script" install-liquibase extra >"$temp/log" 2>&1; then exit 1; fi
if bash "$liquibase_script" invalid >"$temp/log" 2>&1; then exit 1; fi
[ ! -e "$SSH_CAPTURE" ]
bash "$liquibase_script" install-liquibase >"$temp/log" 2>&1
grep -Fxq 'install-liquibase' "$SSH_CAPTURE"
cmp "$SSH_CAPTURE.stdin" pipelines/common/install-tools/liquibase/install-liquibase.sh
bash "$liquibase_script" check-liquibase >"$temp/log" 2>&1
grep -Fq 'Cần apt-get để cài OpenJDK 17' "$SSH_CAPTURE.stdin"
bash "$liquibase_script" verify-liquibase >"$temp/log" 2>&1
grep -Fq 'Đã xác minh Liquibase và driver PostgreSQL' "$SSH_CAPTURE.stdin"
for action in check-liquibase install-liquibase verify-liquibase; do
  for code in 1 255; do
    rc=0
    SSH_CODE="$code" bash "$liquibase_script" "$action" >"$temp/log" 2>&1 || rc=$?
    [ "$rc" = "$code" ]
  done
done
rm -f "$SSH_CAPTURE"
if bash "$script" install-liquibase >"$temp/log" 2>&1; then exit 1; fi
[ ! -e "$SSH_CAPTURE" ]

rm -f "$SSH_CAPTURE"
if bash "$script" workstation-sync extra >"$temp/log" 2>&1; then exit 1; fi
[ ! -e "$SSH_CAPTURE" ]
bash "$script" workstation-sync >"$temp/log" 2>&1
grep -Fxq '/usr/local/sbin/flex-host-transaction' "$SSH_CAPTURE"
grep -Fxq 'workstation-sync' "$SSH_CAPTURE"

for code in 75 255; do
  rc=0
  SSH_CODE="$code" bash "$script" compose-deploy portainer PULL_IMAGE >"$temp/log" 2>&1 || rc=$?
  [ "$rc" = "$code" ]
done

# Kiểm tra nginx-apply, ops-sync, bootstrap
rm -f "$SSH_CAPTURE"
if bash "$script" nginx-apply invalid >"$temp/log" 2>&1; then exit 1; fi
[ ! -e "$SSH_CAPTURE" ]
bash "$script" nginx-apply reload >"$temp/log" 2>&1
grep -Fxq 'nginx-apply' "$SSH_CAPTURE"
grep -Fxq 'reload' "$SSH_CAPTURE"

rm -f "$SSH_CAPTURE"
if bash "$script" ops-sync invalid >"$temp/log" 2>&1; then exit 1; fi
[ ! -e "$SSH_CAPTURE" ]
bash "$script" ops-sync check >"$temp/log" 2>&1
grep -Fxq 'ops-sync' "$SSH_CAPTURE"
grep -Fxq 'check' "$SSH_CAPTURE"

rm -f "$SSH_CAPTURE"
bash "$script" bootstrap apply >"$temp/log" 2>&1
grep -Fxq 'bootstrap' "$SSH_CAPTURE"
grep -Fxq 'apply' "$SSH_CAPTURE"

# Kiểm tra HOST_OPS_PORT != 22 và thiếu biến môi trường
rm -f "$SSH_CAPTURE"
HOST_OPS_PORT=2222 bash "$script" workstation-sync >"$temp/log" 2>&1
grep -Fxq '2222' "$SSH_CAPTURE"

if (unset HOST_OPS_KNOWN_HOST; bash "$script" workstation-sync >"$temp/log" 2>&1); then exit 1; fi

# Kiểm tra health phát hiện cả container restarting lẫn unhealthy (không gộp AND)
cat > "$temp/bin/docker" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  *"--filter status=restarting"*) echo 'svc-restarting (Restarting (1) 5 seconds ago)' ;;
  *"--filter health=unhealthy"*) echo 'svc-unhealthy (Up 2 minutes (unhealthy))' ;;
  *) echo 'NAMES STATUS IMAGE' ;;
esac
EOF
cat > "$temp/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '200'
EOF
chmod 755 "$temp/bin/docker" "$temp/bin/curl"

rm -f "$SSH_CAPTURE"
rc=0
bash "$script" health >"$temp/log" 2>&1 || rc=$?
[ "$rc" -eq 1 ]
grep -Fq 'svc-restarting' "$temp/log"
grep -Fq 'svc-unhealthy' "$temp/log"

# Kiểm tra git-pull (run_sudo_launcher) và nginx-smoke (actions/host-checks.sh)
rm -f "$SSH_CAPTURE"
bash "$script" git-pull >"$temp/log" 2>&1
grep -Fxq '/usr/local/sbin/flex-git-pull' "$SSH_CAPTURE"

rc=0
SSH_CODE=1 bash "$script" git-pull >"$temp/log" 2>&1 || rc=$?
[ "$rc" -eq 1 ]
grep -Fq '[THIẾU]' "$temp/log"

bash "$script" nginx-smoke >"$temp/log" 2>&1
grep -Fq 'HTTP 200' "$temp/log"

# Kiểm tra script kiểm tra host với Java thiếu, Java cũ và bản cài dở.
source pipelines/common/install-tools/liquibase/liquibase-actions.sh
run_on_host() { cat > "$temp/check-liquibase.sh"; }
handle_liquibase_action check-liquibase
sed -i "s@/opt/liquibase/5.0.2@$temp/target@g; s@/usr/local/bin/liquibase@$temp/link@g" "$temp/check-liquibase.sh"
cat > "$temp/precheck-env" <<'EOF'
command() {
  if [ "$1" = -v ] && [ "$2" = java ]; then [ "${TEST_JAVA:-missing}" != missing ]; return; fi
  if [ "$1" = -v ] && [ "$2" = apt-get ]; then [ "${TEST_APT:-yes}" = yes ]; return; fi
  builtin command "$@"
}
java() { printf 'openjdk version "%s"\n' "$TEST_JAVA" >&2; }
sudo() { return 0; }
export -f command java sudo
EOF
source "$temp/precheck-env"
TEST_JAVA=missing TEST_APT=yes bash "$temp/check-liquibase.sh" > "$temp/log" 2>&1
if TEST_JAVA=missing TEST_APT=no bash "$temp/check-liquibase.sh" > "$temp/log" 2>&1; then exit 1; fi
if TEST_JAVA=11 TEST_APT=yes bash "$temp/check-liquibase.sh" > "$temp/log" 2>&1; then exit 1; fi
TEST_JAVA=17 TEST_APT=yes bash "$temp/check-liquibase.sh" > "$temp/log" 2>&1
mkdir "$temp/target"
TEST_JAVA=17 TEST_APT=yes bash "$temp/check-liquibase.sh" > "$temp/log" 2>&1
unset -f command java sudo

echo 'SSH: kiểm thử đạt.'
