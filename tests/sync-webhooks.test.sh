#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
mkdir -p "$temp/bin"
cat > "$temp/bin/curl" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
cat >/dev/null
if [[ " $* " == *' -X '* ]]; then
    printf '%s\n' "$*" >> "$TEST_LOG"
    exit 0
fi
case "$TEST_CASE" in
    missing) echo '[]' ;;
    matching) echo '[{"id":1,"active":true,"events":["push","issues"],"config":{"url":"https://jenkins.example/github-webhook/"}}]' ;;
    disabled) echo '[{"id":1,"active":false,"events":["issues"],"config":{"url":"https://jenkins.example/github-webhook/"}}]' ;;
    duplicate) echo '[{"id":1,"config":{"url":"https://jenkins.example/github-webhook/"}},{"id":2,"config":{"url":"https://jenkins.example/github-webhook/"}}]' ;;
esac
EOF
chmod +x "$temp/bin/curl"
export PATH="$temp/bin:$PATH" TEST_LOG="$temp/log" WEBHOOK_CONFIG="$temp/webhooks.json" GH_TOKEN='test-token'
cat > "$WEBHOOK_CONFIG" <<'EOF'
{"jenkinsUrl":"https://jenkins.example","repositories":["owner/db","owner/platform","owner/ci"]}
EOF
script="$repo/pipelines/database/sync-webhooks.sh"
export TEST_CASE=missing
if bash "$script" --check >/dev/null; then exit 1; fi
bash "$script" --apply >/dev/null
[ "$(grep -c -- '-X POST' "$TEST_LOG")" -eq 3 ]
: > "$TEST_LOG"
export TEST_CASE=matching
bash "$script" --check >/dev/null
bash "$script" --apply >/dev/null
[ ! -s "$TEST_LOG" ]
export TEST_CASE=disabled
bash "$script" --apply >/dev/null
[ "$(grep -c -- '-X PATCH' "$TEST_LOG")" -eq 3 ]
[ "$(grep -c '"add_events"' "$TEST_LOG")" -eq 3 ]
: > "$TEST_LOG"
export TEST_CASE=duplicate
if bash "$script" --apply >/dev/null 2>&1; then exit 1; fi
[ ! -s "$TEST_LOG" ]
printf '%s\n' '{"jenkinsUrl":"https://jenkins.example","repositories":["owner/db","owner/db"]}' > "$WEBHOOK_CONFIG"
if bash "$script" --apply >/dev/null 2>&1; then exit 1; fi
[ ! -s "$TEST_LOG" ]
echo 'Đồng bộ webhook: kiểm thử đạt.'
