#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo"
script="$repo/shared/host-ops/host-bootstrap.sh"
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
echo 'SSH: kiểm thử đạt.'
