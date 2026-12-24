#!/usr/bin/env bash
# Helper quản lý Private Git State cho pipeline database (CI & CD).
# Tách biệt khỏi $JENKINS_HOME để tránh Single Point of Failure trên đĩa cục bộ.

_DB_STATE_TEMP_KNOWN_HOSTS=""

_state_prepare_ssh() {
  local repo="${DB_STATE_REPO:?Thiếu biến DB_STATE_REPO}"
  if [[ "$repo" != git@* && "$repo" != ssh://* ]]; then
    unset _DB_STATE_GIT_SSH_CMD
    return 0
  fi

  local key="${DB_STATE_SSH_KEY:-}"
  [ -r "$key" ] || { echo "LỖI: Thiếu khóa SSH DB_STATE_SSH_KEY cho repo state: $repo" >&2; return 1; }

  local known_hosts="${DB_STATE_KNOWN_HOSTS:-}"
  if [ -z "$known_hosts" ]; then
    _DB_STATE_TEMP_KNOWN_HOSTS="$(mktemp)"
    chmod 600 "$_DB_STATE_TEMP_KNOWN_HOSTS"
    # Khóa công khai ed25519 chính thức của GitHub (đồng bộ với jenkins.yaml).
    cat > "$_DB_STATE_TEMP_KNOWN_HOSTS" <<'EOF'
github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
[ssh.github.com]:443 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl
EOF
    known_hosts="$_DB_STATE_TEMP_KNOWN_HOSTS"
  fi

  printf -v _DB_STATE_GIT_SSH_CMD \
    'ssh -i %q -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o UserKnownHostsFile=%q' \
    "$key" "$known_hosts"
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

  _state_prepare_ssh
  rm -rf -- "$DB_STATE_DIR"
  state_git clone --branch "$branch" --single-branch "$repo" "$DB_STATE_DIR" >/dev/null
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
      state_git -C "$DB_STATE_DIR" add -A -- "$p"
    fi
  done

  if state_git -C "$DB_STATE_DIR" diff --cached --quiet; then
    return 0
  fi

  state_git -C "$DB_STATE_DIR" commit -m "$message" >/dev/null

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

state_cleanup() {
  if [ -n "${_DB_STATE_TEMP_KNOWN_HOSTS:-}" ]; then
    rm -f -- "$_DB_STATE_TEMP_KNOWN_HOSTS"
    _DB_STATE_TEMP_KNOWN_HOSTS=""
  fi
  if [ -n "${DB_STATE_DIR:-}" ]; then
    rm -rf -- "$DB_STATE_DIR"
  fi
}
