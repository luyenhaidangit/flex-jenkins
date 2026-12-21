#!/usr/bin/env bash
set -euo pipefail

mode="${1:---check}"
if [ "$#" -gt 1 ] || { [ "$mode" != '--check' ] && [ "$mode" != '--apply' ]; }; then
    echo 'Cách dùng: bash pipelines/database/sync-webhooks.sh [--check|--apply]' >&2
    exit 2
fi
: "${GH_TOKEN:?Cần đặt GH_TOKEN}"
config="${WEBHOOK_CONFIG:-$(dirname "$0")/webhooks.json}"
if ! jq -e '(.jenkinsUrl | type == "string") and
    (.repositories | type == "array" and length > 0 and all(.[]; type == "string" and test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")) and length == (unique | length))' "$config" >/dev/null; then
    echo 'Cấu hình webhook không hợp lệ.' >&2
    exit 2
fi
if [[ "$GH_TOKEN" == *$'\n'* || "$GH_TOKEN" == *$'\r'* || "$GH_TOKEN" == *'"'* || "$GH_TOKEN" == *'\'* ]]; then
    echo 'GH_TOKEN chứa ký tự không hợp lệ.' >&2
    exit 2
fi
api() {
    printf 'header = "Authorization: Bearer %s"\n' "$GH_TOKEN" |
        curl --fail --silent --show-error --max-time 30 -K - -H 'Accept: application/vnd.github+json' "$@"
}
jenkins_url="$(jq -r '.jenkinsUrl' "$config")"
url="${jenkins_url%/}/github-webhook/"
if [[ ! "$url" =~ ^https://[^/?#]+(/[^?#]*)?/github-webhook/$ ]]; then
    echo 'jenkinsUrl phải là URL HTTPS, không có query hoặc fragment.' >&2
    exit 2
fi

changed=0
mapfile -t repositories < <(jq -r '.repositories[]' "$config")
for repo in "${repositories[@]}"; do
    path="https://api.github.com/repos/$repo/hooks"
    page=1
    hooks='[]'
    while :; do
        result="$(api "$path?per_page=100&page=$page")"
        hooks="$(jq -c --argjson page "$result" --arg url "$url" '. + [$page[] | select(.config.url == $url)]' <<< "$hooks")"
        [ "$(jq 'length' <<< "$result")" -eq 100 ] || break
        page=$((page + 1))
    done
    count="$(jq 'length' <<< "$hooks")"
    if [ "$count" -gt 1 ]; then
        echo "$repo: có nhiều webhook cùng URL; cần xử lý thủ công." >&2
        exit 1
    fi
    if [ "$count" -eq 0 ]; then
        echo "$repo: thiếu webhook"
        changed=1
        if [ "$mode" = '--apply' ]; then
            payload="$(jq -nc --arg url "$url" '{name:"web", active:true, events:["push"], config:{url:$url, content_type:"json", insecure_ssl:"0"}}')"
            api -X POST -H 'Content-Type: application/json' --data-binary "$payload" "$path" >/dev/null
            echo "$repo: đã tạo"
        fi
    elif ! jq -e '.[0].active and (.[0].events | index("push") != null)' <<< "$hooks" >/dev/null; then
        id="$(jq -r '.[0].id' <<< "$hooks")"
        echo "$repo: webhook chưa bật hoặc thiếu sự kiện push"
        changed=1
        if [ "$mode" = '--apply' ]; then
            api -X PATCH -H 'Content-Type: application/json' --data-binary '{"active":true,"add_events":["push"]}' "$path/$id" >/dev/null
            echo "$repo: đã cập nhật"
        fi
    else
        echo "$repo: đã khớp"
    fi
done

if [ "$mode" = '--check' ] && [ "$changed" -ne 0 ]; then exit 1; fi
