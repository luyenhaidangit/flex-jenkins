#!/usr/bin/env bash
# Helper quản lý Private Git State cho pipeline database (CI & CD).
# Tách biệt khỏi $JENKINS_HOME để tránh Single Point of Failure trên đĩa cục bộ.

_DB_STATE_TEMP_KNOWN_HOSTS=""

# In lệnh SSH dùng một khóa cụ thể, chỉ tin host key GitHub đã ghim.
_git_ssh_command() {
  local key="$1" known_hosts="${DB_STATE_KNOWN_HOSTS:-}"
  if [ -z "$known_hosts" ]; then
    known_hosts="$_DB_STATE_TEMP_KNOWN_HOSTS"
    # Khóa công khai ed25519 chính thức của GitHub (đồng bộ với jenkins.yaml).
    cat > "$known_hosts" <<'EOF'
github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
[ssh.github.com]:443 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
EOF
  fi
  printf 'ssh -i %q -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=%q' \
    "$key" "$known_hosts"
}

_is_ssh_repo() { [[ "$1" == git@* || "$1" == ssh://* ]]; }

_state_prepare_ssh() {
  local repo="${DB_STATE_REPO:?Thiếu biến DB_STATE_REPO}"
  _DB_STATE_TEMP_KNOWN_HOSTS="$(mktemp)" || return 1
  unset _DB_STATE_GIT_SSH_CMD
  _is_ssh_repo "$repo" || return 0
  [ -r "${DB_STATE_SSH_KEY:-}" ] || { echo "LỖI: Thiếu khóa SSH DB_STATE_SSH_KEY cho repo state: $repo" >&2; return 1; }
  _DB_STATE_GIT_SSH_CMD="$(_git_ssh_command "$DB_STATE_SSH_KEY")"
}

state_git() {
  if [ -n "${_DB_STATE_GIT_SSH_CMD:-}" ]; then
    GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="$_DB_STATE_GIT_SSH_CMD" git "$@"
  else
    GIT_TERMINAL_PROMPT=0 git "$@"
  fi
}

state_init() {
  local repo="${DB_STATE_REPO:?Thiếu biến DB_STATE_REPO}"
  local branch="${DB_STATE_BRANCH:-main}"
  [[ "$branch" =~ ^[a-zA-Z0-9._/-]+$ ]] || { echo "LỖI: DB_STATE_BRANCH không hợp lệ: $branch" >&2; return 1; }

  export DB_STATE_BRANCH="$branch"
  export DB_STATE_DIR="${DB_STATE_DIR:-${WORKSPACE:-$PWD}/.db-state}"

  # Trả lỗi tường minh: set -e không có tác dụng khi hàm được gọi trong if hoặc ||.
  _state_prepare_ssh || return 1
  rm -rf -- "$DB_STATE_DIR"
  state_git clone --branch "$branch" --single-branch "$repo" "$DB_STATE_DIR" >/dev/null || return 1
  state_git -C "$DB_STATE_DIR" config user.name "${DB_STATE_GIT_USER_NAME:-flex-jenkins-bot}"
  state_git -C "$DB_STATE_DIR" config user.email "${DB_STATE_GIT_USER_EMAIL:-jenkins@flex.local}"
}

state_commit_and_push() {
  local message="${1:?Thiếu commit message}"
  shift
  [ "$#" -gt 0 ] || { echo "LỖI: Cần ít nhất một đường dẫn cần commit." >&2; return 1; }

  local p
  for p in "$@"; do
    if [ -e "$DB_STATE_DIR/$p" ] || state_git -C "$DB_STATE_DIR" ls-files --error-unmatch -- "$p" >/dev/null 2>&1; then
      state_git -C "$DB_STATE_DIR" add -A -- "$p" || { echo "LỖI: Không thêm được $p vào commit trạng thái." >&2; return 1; }
    fi
  done

  if state_git -C "$DB_STATE_DIR" diff --cached --quiet; then
    return 0
  fi

  # Phải trả lỗi tường minh, nếu không push sẽ báo thành công dù chưa có commit mới.
  state_git -C "$DB_STATE_DIR" commit -m "$message" >/dev/null || { echo "LỖI: Không tạo được commit trạng thái." >&2; return 1; }

  local retries="${DB_STATE_PUSH_RETRIES:-3}"
  local attempt=1
  while [ "$attempt" -le "$retries" ]; do
    if state_git -C "$DB_STATE_DIR" push origin "$DB_STATE_BRANCH" >/dev/null 2>&1; then
      return 0
    fi
    if [ "$attempt" -lt "$retries" ]; then
      sleep "$((attempt * 2))"
      if ! state_git -C "$DB_STATE_DIR" pull --rebase origin "$DB_STATE_BRANCH" >/dev/null 2>&1; then
        state_git -C "$DB_STATE_DIR" rebase --abort >/dev/null 2>&1 || true
        echo "LỖI: Không thể rebase khi đồng bộ Private Git State (nhánh $DB_STATE_BRANCH)." >&2
        return 1
      fi
    fi
    attempt=$((attempt + 1))
  done

  echo "LỖI: Không thể push Private Git State lên $DB_STATE_REPO ($DB_STATE_BRANCH) sau $retries lần thử." >&2
  return 1
}

# Đánh dấu commit đã triển khai trên flex-database bằng tag bất biến để kiểm tra PR không cần đọc repo state.
push_release_tag() {
  local tag="${1:?}" commit="${2:?}" repo="${DB_SOURCE_REPO:?Thiếu biến DB_SOURCE_REPO}" dir ssh_cmd="" existing rc=0
  if _is_ssh_repo "$repo"; then
    [ -r "${DB_SOURCE_SSH_KEY:-}" ] || { echo "LỖI: Thiếu khóa SSH DB_SOURCE_SSH_KEY cho $repo" >&2; return 1; }
    ssh_cmd="$(_git_ssh_command "$DB_SOURCE_SSH_KEY")"
  fi
  source_git() { GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="${ssh_cmd:-ssh}" git "$@"; }

  existing="$(source_git ls-remote "$repo" "refs/tags/$tag" | cut -f1)" || return 1
  if [ -n "$existing" ]; then
    [ "$existing" = "$commit" ] && return 0
    echo "LỖI: Tag $tag đã tồn tại và trỏ tới commit khác." >&2
    return 1
  fi
  dir="$(mktemp -d)" || return 1
  { git init -q --bare "$dir" &&
    source_git -C "$dir" fetch -q --depth=1 "$repo" "$commit" &&
    source_git -C "$dir" push -q "$repo" "$commit:refs/tags/$tag"; } || rc=1
  rm -rf -- "$dir"
  return "$rc"
}

state_cleanup() {
  if [ -n "${_DB_STATE_TEMP_KNOWN_HOSTS:-}" ]; then
    rm -f -- "$_DB_STATE_TEMP_KNOWN_HOSTS"
    _DB_STATE_TEMP_KNOWN_HOSTS=""
  fi
  if [ -n "${DB_STATE_DIR:-}" ]; then
    rm -rf -- "$DB_STATE_DIR"
  fi
}

# Ghi bản phát hành bất biến releases/<phiên bản>/ cùng ci/last-ci.json; in "<phiên bản> new|existing".
# Cùng image, schema và PostgreSQL thì dùng lại bản cũ; khác thì thêm -r2, -r3. Gọi sau state_init.
publish_release() { # <release.json> <schema.sql>
  local release="${1:?}" schema="${2:?}" base commit version dir n=1 status=new tmp
  base="$(jq -er '.releaseVersion' "$release")" && commit="$(jq -er '.commit' "$release")" || return 1
  base="$base-${commit:0:7}" version="$base"
  while dir="$DB_STATE_DIR/releases/$version"; [ -e "$dir/release.json" ]; do
    if jq -e --slurpfile new "$release" '[.imageDigest, .schemaHash, .postgresImage] == ($new[0] | [.imageDigest, .schemaHash, .postgresImage])' \
      "$dir/release.json" >/dev/null; then
      status=existing
      break
    fi
    n=$((n + 1)) version="$base-r$n"
  done
  tmp="$(mktemp)" || return 1
  if [ "$status" = existing ]; then
    jq --slurpfile old "$dir/release.json" '.artifactVersion=$old[0].artifactVersion | .createdAt=$old[0].createdAt' "$release" > "$tmp" || return 1
  else
    jq --arg v "$version" --arg t "$(date -u +%FT%TZ)" '.artifactVersion=$v | .createdAt=$t' "$release" > "$tmp" || return 1
  fi
  cat "$tmp" > "$release" && rm -f -- "$tmp" || return 1
  mkdir -p "$DB_STATE_DIR/ci" "$dir" || return 1
  cp "$release" "$DB_STATE_DIR/ci/last-ci.json" || return 1
  if [ "$status" = new ]; then
    cp "$release" "$dir/release.json" && cp "$schema" "$dir/schema.sql" || return 1
  fi
  # Nơi khác ghi cùng phiên bản giữa chừng thì rebase xung đột và hàm trả lỗi, không ghi đè.
  state_commit_and_push "ci(flex_core): release $version (build #$(jq -r '.ciBuild' "$release"))" "ci/last-ci.json" "releases/$version" || return 1
  printf '%s %s\n' "$version" "$status"
}

# Danh sách phiên bản mới nhất trước, cho dropdown của job deploy.
write_release_catalog() { # <file đích>
  local target="${1:?}"
  mkdir -p "$(dirname "$target")" || return 1
  find "$DB_STATE_DIR/releases" -mindepth 2 -maxdepth 2 -name release.json -exec cat {} + |
    jq -s -r 'sort_by(.createdAt, .artifactVersion) | reverse | .[:20][].artifactVersion' > "$target.tmp" || return 1
  mv -f -- "$target.tmp" "$target"
}

# Có cần gọi deploy dev không: bản chưa xác minh ở dev và nội dung artifact còn khớp đỉnh main.
# Lỗi git trả mã lớn hơn 1 để không bị hiểu nhầm là "không cần".
dev_deploy_needed() { # <version> <repo nguồn> <đường dẫn artifact...>
  local version="${1:?}" source_dir="${2:?}" rc=0
  shift 2
  if [ -e "$DB_STATE_DIR/databases/flex_core/dev/verified/$version.json" ]; then
    echo "Bản $version đã được xác minh ở dev; không tự triển khai."
    return 1
  fi
  git -C "$source_dir" diff --quiet HEAD origin/main -- "$@" || rc=$?
  [ "$rc" != 1 ] || echo "Đỉnh main đã đổi nội dung artifact; bản $version không tự triển khai."
  [ "$rc" = 0 ] || return "$rc"
}

# Commit mới có phải hậu duệ của commit cũ trên repo nguồn không.
is_descendant() { # <commit cũ> <commit mới>
  local old="${1:?}" new="${2:?}" repo="${DB_SOURCE_REPO:?Thiếu biến DB_SOURCE_REPO}" dir ssh_cmd="ssh" rc=0
  if _is_ssh_repo "$repo"; then
    [ -r "${DB_SOURCE_SSH_KEY:-}" ] || { echo "LỖI: Thiếu khóa SSH DB_SOURCE_SSH_KEY cho $repo" >&2; return 1; }
    ssh_cmd="$(_git_ssh_command "$DB_SOURCE_SSH_KEY")"
  fi
  dir="$(mktemp -d)" || return 1
  { git init -q --bare "$dir" &&
    GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="$ssh_cmd" git -C "$dir" fetch -q "$repo" "$old" "$new" &&
    git -C "$dir" merge-base --is-ancestor "$old" "$new"; } || rc=1
  rm -rf -- "$dir"
  return "$rc"
}
