#!/usr/bin/env bash
set -euo pipefail

repo="$(cd "$(dirname "$0")/.." && pwd)"
helper="$repo/pipelines/database/state-git.sh"
temp="$(mktemp -d)"
trap 'rm -rf -- "$temp"' EXIT

bare="$temp/state.git"
seed="$temp/seed"
git init --bare --initial-branch=main "$bare" >/dev/null
git clone "$bare" "$seed" >/dev/null 2>&1
git -C "$seed" config user.name "test"
git -C "$seed" config user.email "test@flex.local"
printf '# flex-database-state\n' > "$seed/README.md"
git -C "$seed" add README.md
git -C "$seed" commit -m "init" >/dev/null
git -C "$seed" push -u origin main >/dev/null 2>&1

# 1. Test state_init + state_commit_and_push cơ bản và bỏ qua khi không đổi
(
  source "$helper"
  export DB_STATE_REPO="$bare"
  export DB_STATE_BRANCH="main"
  export DB_STATE_DIR="$temp/work-1"
  export DB_STATE_PUSH_RETRIES=2

  state_init
  mkdir -p "$DB_STATE_DIR/ci"
  printf '{"commit":"1111111111111111111111111111111111111111"}\n' > "$DB_STATE_DIR/ci/last-ci.json"
  state_commit_and_push "ci: build 1" "ci/last-ci.json"

  before_rev="$(git -C "$bare" rev-parse main)"
  # Không có thay đổi -> không tạo commit rỗng
  state_commit_and_push "ci: no-op" "ci/last-ci.json"
  after_rev="$(git -C "$bare" rev-parse main)"
  [ "$before_rev" = "$after_rev" ]

  state_cleanup
  [ ! -e "$DB_STATE_DIR" ]
)

# 2. Test 2 tiến trình (CI & CD) push đồng thời trên 2 file khác nhau -> tự rebase sạch
(
  source "$helper"
  export DB_STATE_REPO="$bare"
  export DB_STATE_BRANCH="main"
  export DB_STATE_PUSH_RETRIES=3

  export DB_STATE_DIR="$temp/work-ci"
  state_init

  (
    source "$helper"
    export DB_STATE_REPO="$bare"
    export DB_STATE_BRANCH="main"
    export DB_STATE_DIR="$temp/work-cd"
    state_init
    mkdir -p "$DB_STATE_DIR/databases/flex_core/dev"
    printf '{"commit":"2222222222222222222222222222222222222222"}\n' > "$DB_STATE_DIR/databases/flex_core/dev/pending.json"
    state_commit_and_push "cd: pending" "databases/flex_core/dev/pending.json"
    state_cleanup
  )

  # Tiến trình CI đang ở commit cũ nhưng sửa file khác -> push lần 1 lỗi non-ff, tự pull --rebase và push thành công
  printf '{"commit":"2222222222222222222222222222222222222222"}\n' > "$DB_STATE_DIR/ci/last-ci.json"
  state_commit_and_push "ci: build 2" "ci/last-ci.json"
  state_cleanup
)

# 3. Test xóa pending.json + ghi last-success.json, và xử lý file không tồn tại an toàn
(
  source "$helper"
  export DB_STATE_REPO="$bare"
  export DB_STATE_BRANCH="main"
  export DB_STATE_DIR="$temp/work-cd-2"
  state_init
  [ -f "$DB_STATE_DIR/databases/flex_core/dev/pending.json" ]
  printf '{"result":"verified"}\n' > "$DB_STATE_DIR/databases/flex_core/dev/last-success.json"
  rm -f "$DB_STATE_DIR/databases/flex_core/dev/pending.json"
  state_commit_and_push "cd: verified" "databases/flex_core/dev/last-success.json" "databases/flex_core/dev/pending.json"

  # Gọi lại khi pending.json không còn tồn tại lẫn không còn tracked -> vẫn không lỗi
  printf '{"result":"verified-2"}\n' > "$DB_STATE_DIR/databases/flex_core/dev/last-success.json"
  state_commit_and_push "cd: verified 2" "databases/flex_core/dev/last-success.json" "databases/flex_core/dev/pending.json"
  state_cleanup
)

verify="$temp/verify"
git clone "$bare" "$verify" >/dev/null 2>&1
[ -f "$verify/ci/last-ci.json" ]
[ -f "$verify/databases/flex_core/dev/last-success.json" ]
[ ! -e "$verify/databases/flex_core/dev/pending.json" ]
grep -Fq '"verified-2"' "$verify/databases/flex_core/dev/last-success.json"

# 4. Test fail-fast khi repo SSH thiếu khóa DB_STATE_SSH_KEY
if (
  source "$helper"
  export DB_STATE_REPO="git@github.com:luyenhaidangit/flex-database-state.git"
  export DB_STATE_BRANCH="main"
  export DB_STATE_DIR="$temp/work-fail"
  unset DB_STATE_SSH_KEY
  state_init
) >"$temp/err.log" 2>&1; then
  echo "LỖI: Đáng lẽ phải fail khi thiếu DB_STATE_SSH_KEY." >&2
  exit 1
fi
grep -Fq 'DB_STATE_SSH_KEY' "$temp/err.log"

# 5. Commit thất bại phải trả lỗi, kể cả khi set -e bị vô hiệu vì hàm nằm trong if
(
  source "$helper"
  export DB_STATE_REPO="$bare" DB_STATE_BRANCH="main" DB_STATE_DIR="$temp/work-commit-fail" DB_STATE_PUSH_RETRIES=1
  state_init
  printf '#!/bin/sh\nexit 1\n' > "$DB_STATE_DIR/.git/hooks/pre-commit"
  chmod +x "$DB_STATE_DIR/.git/hooks/pre-commit"
  printf '{}\n' > "$DB_STATE_DIR/pending.json"
  if state_commit_and_push "cd: pending" "pending.json" 2>/dev/null; then
    echo "LỖI: Commit thất bại nhưng state_commit_and_push vẫn báo thành công." >&2
    exit 1
  fi
  state_cleanup
)

# 6. Bản phát hành bất biến: đặt phiên bản, dùng lại, hậu tố -rN, danh sách mới nhất trước
(
  source "$helper"
  export DB_STATE_REPO="$bare" DB_STATE_BRANCH="main" DB_STATE_DIR="$temp/work-release" DB_STATE_PUSH_RETRIES=2
  state_init
  printf 'CREATE TABLE a ();\n' > "$temp/schema.sql"
  make() { # <digest> <schemaHash> <postgresImage> <ciBuild> [commit]
    jq -n --arg d "$1" --arg s "$2" --arg p "$3" --arg b "$4" --arg c "${5:-e6e7aa112d2eb663e268c0d79ee110da8e87668b}" \
      '{releaseVersion:"1.0.0.1",commit:$c,imageDigest:$d,schemaHash:$s,postgresImage:$p,ciBuild:$b}' > "$temp/release.json"
  }
  publish() { publish_release "$temp/release.json" "$temp/schema.sql"; }
  make d1 s1 p1 1
  [ "$(publish)" = "1.0.0.1-e6e7aa1 new" ]
  [ "$(jq -r .artifactVersion "$temp/release.json")" = 1.0.0.1-e6e7aa1 ]
  make d1 s1 p1 2
  [ "$(publish)" = "1.0.0.1-e6e7aa1 existing" ]
  [ "$(git -C "$bare" show main:releases/1.0.0.1-e6e7aa1/release.json | jq -r .ciBuild)" = 1 ]
  [ "$(git -C "$bare" show main:ci/last-ci.json | jq -r '.ciBuild + " " + .artifactVersion')" = "2 1.0.0.1-e6e7aa1" ]
  sleep 1
  make d1 s1 p2 3
  [ "$(publish)" = "1.0.0.1-e6e7aa1-r2 new" ]
  sleep 1
  make d1 s2 p2 4
  [ "$(publish)" = "1.0.0.1-e6e7aa1-r3 new" ]
  write_release_catalog "$temp/catalog/artifacts.txt"
  [ "$(head -1 "$temp/catalog/artifacts.txt")" = 1.0.0.1-e6e7aa1-r3 ]
  [ "$(wc -l < "$temp/catalog/artifacts.txt")" = 3 ]

  # Nơi khác ghi cùng phiên bản giữa chừng: dừng, không ghi đè.
  other="$temp/other"
  git clone -q "$bare" "$other"
  mkdir -p "$other/releases/1.0.0.1-aaaaaaa"
  echo '{"imageDigest":"khac"}' > "$other/releases/1.0.0.1-aaaaaaa/release.json"
  git -C "$other" add -A && git -C "$other" -c user.name=t -c user.email=t@flex.local commit -qm khac && git -C "$other" push -q origin HEAD:main
  make d9 s9 p9 5 aaaaaaabbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  if publish >/dev/null 2>&1; then echo "LỖI: Đã ghi đè phiên bản của nơi khác." >&2; exit 1; fi
  [ "$(git -C "$bare" show main:releases/1.0.0.1-aaaaaaa/release.json | jq -r .imageDigest)" = khac ]
  state_cleanup
)

# 7. Danh sách vẫn đúng khi số bản đủ lớn để find phải chia lô
(
  source "$helper"
  export DB_STATE_DIR="$temp/work-many"
  pad="$(printf 'x%.0s' {1..150})"
  for i in $(seq -w 1 1500); do
    mkdir -p "$DB_STATE_DIR/releases/$pad-$i"
    printf '{"createdAt":"%s","artifactVersion":"v%s"}\n' "$i" "$i" > "$DB_STATE_DIR/releases/$pad-$i/release.json"
  done
  write_release_catalog "$temp/many.txt"
  [ "$(wc -l < "$temp/many.txt")" = 20 ]
  [ "$(head -1 "$temp/many.txt")" = v1500 ]
)

# 8. Gọi deploy dev: bản chưa xác minh ở dev và nội dung artifact còn khớp đỉnh main
(
  source "$helper"
  export DB_STATE_DIR="$temp/work-need"
  src="$temp/source"
  git init -q -b main "$src"
  commit_file() { mkdir -p "$src/$(dirname "$1")"; echo "$2" > "$src/$1"; git -C "$src" add -A; git -C "$src" -c user.name=t -c user.email=t@flex.local commit -qm "$1"; }
  commit_file databases/a.sql 1
  built="$(git -C "$src" rev-parse HEAD)"
  tip() { git -C "$src" update-ref refs/remotes/origin/main HEAD; git -C "$src" checkout -q --detach "$built"; }
  needed() { dev_deploy_needed v1 "$src" databases; }
  tip; needed
  git -C "$src" checkout -q main; commit_file docs/b.md 1; tip; needed
  git -C "$src" checkout -q main; commit_file databases/a.sql 2; tip
  if needed >/dev/null; then echo "LỖI: Bản cũ hơn đỉnh main vẫn được gọi deploy." >&2; exit 1; fi
  git -C "$src" update-ref refs/remotes/origin/main "$built"
  mkdir -p "$DB_STATE_DIR/databases/flex_core/dev/verified"
  echo '{}' > "$DB_STATE_DIR/databases/flex_core/dev/verified/v1.json"
  if needed >/dev/null; then echo "LỖI: Bản đã xác minh ở dev vẫn được gọi deploy." >&2; exit 1; fi
)

echo "OK: database-state-git.test.sh passed"
