#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
script="$repo/shared/host-runner/run-on-host.sh"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT
export SSH_CAPTURE="$temp/ssh"
export HOST_OPS_HOST=fixture.test HOST_OPS_PORT=22 HOST_OPS_USER=flex-ops
export HOST_OPS_KEY="$temp/key" HOST_OPS_KNOWN_HOST='ssh-ed25519 fixture-key'
cat > "$temp/ssh-command" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$SSH_CAPTURE"
if [ "${*: -1}" = install-liquibase ]; then cat > "$SSH_CAPTURE.stdin"; fi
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
bash "$script" install-liquibase >"$temp/log" 2>&1
grep -Fxq 'install-liquibase' "$SSH_CAPTURE"
cmp "$SSH_CAPTURE.stdin" pipelines/infra/install-tools/install-liquibase.sh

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

echo 'SSH: kiểm thử đạt.'
