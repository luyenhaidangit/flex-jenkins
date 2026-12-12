#!/usr/bin/env bash
# Điểm vào điều phối thao tác lên Host Ubuntu qua SSH bằng tài khoản flex-ops (không phải root, xem setup/05-init-host-ops.sh).
# Cần các biến HOST_OPS_HOST, HOST_OPS_PORT, HOST_OPS_KEY (đường dẫn file khoá riêng), HOST_OPS_USER, HOST_OPS_KNOWN_HOST (do Jenkinsfile cấp từ credential).
# Cách dùng: bash shared/host-runner/run-on-host.sh <hành động> [đối số]

set -euo pipefail

ACTION="${1:?Cách dùng: run-on-host.sh <hành động> [đối số]}"
shift
export LC_ALL=C
case "$ACTION" in
  compose-deploy)
    if [ "$#" -ne 2 ] || ! [[ "$1" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}$ ]] \
      || ! [[ "$2" =~ ^(PULL_IMAGE|BUILD_ON_SERVER)$ ]]; then
      echo '[THIẾU] validate: SERVICE hoặc DEPLOY_MODE không hợp lệ.' >&2
      exit 2
    fi
    ;;
  nginx-deploy|nginx-apply)
    [ "$#" -eq 1 ] && [[ "$1" =~ ^(static|reload|recreate)$ ]] || exit 2
    ;;
  ops-sync|bootstrap)
    [ "$#" -eq 1 ] && [[ "$1" =~ ^(check|apply)$ ]] || exit 2
    ;;
  *) [ "$#" -eq 0 ] || exit 2 ;;
esac
DISK_WARN_PCT="${DISK_WARN_PCT:-85}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=shared/host-runner/host-ssh.sh
source "$SCRIPT_DIR/host-ssh.sh"
# shellcheck source=shared/host-runner/actions/host-checks.sh
source "$SCRIPT_DIR/actions/host-checks.sh"
# shellcheck source=pipelines/infra/install-tools/liquibase/liquibase-actions.sh
source "$SCRIPT_DIR/../../pipelines/infra/install-tools/liquibase/liquibase-actions.sh"

run_on_host() {
  host_ssh bash -s --
}

# Chạy một script của repo trên host bằng file tạm (stdin của lệnh bên trong không bị nuốt mất script), xoá file khi xong.
run_host_script_file() {
  local script_file="$1"
  shift
  # shellcheck disable=SC2016
  local remote_snippet='
    set -euo pipefail
    tmp="$(mktemp /tmp/flex-host-job.XXXXXX.sh)"
    trap '\''rm -f "$tmp"'\'' EXIT
    cat > "$tmp"
    SKIP_MEMORY_REPORT=1 /bin/bash "$tmp" "$@" </dev/null
  '
  local remote_cmd
  remote_cmd="$(printf '%q ' bash -c "$remote_snippet" _ "$@")"
  host_ssh "$remote_cmd" < "$script_file"
}

# Gọi launcher sudo -n trên host và in thông báo lỗi khi thất bại không phải lỗi kết nối SSH (255).
# Sử dụng chuỗi "%d" trong error_fmt để chèn mã thoát thực tế nếu cần.
run_sudo_launcher() {
  local error_fmt="$1"
  shift
  local rc=0
  host_ssh sudo -n "$@" </dev/null || rc=$?
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 255 ] && [ -n "$error_fmt" ]; then
    # shellcheck disable=SC2059
    printf "$error_fmt\n" "$rc" >&2
  fi
  return "$rc"
}

case "$ACTION" in
  git-pull)
    # Cập nhật bản clone flex-environment trên host (launcher root-owned chạy git pull --ff-only bằng chủ sở hữu clone).
    run_sudo_launcher \
      "[THIẾU]  Không cập nhật được bản clone trên host (git pull --ff-only thất bại hoặc 'flex-git-pull' bị từ chối quyền, mã %d); chạy 'sudo bash setup/05-init-host-ops.sh --check' và 'git -C <clone> status' trên host." \
      /usr/local/sbin/flex-git-pull
    ;;

  memory|swap-check|disk-check|disk-prune|health|nginx-smoke)
    handle_host_check_action "$ACTION"
    ;;

  check-liquibase|verify-liquibase|install-liquibase)
    handle_liquibase_action "$ACTION"
    ;;

  compose-deploy|nginx-deploy|nginx-apply|openbao-sync|workstation-sync|ops-sync|bootstrap)
    run_sudo_launcher \
      "[THIẾU] Giao dịch $ACTION thất bại (mã %d). Kiểm tra bước lỗi phía trên và launcher trên host." \
      /usr/local/sbin/flex-host-transaction "$ACTION" "$@"
    ;;

  *)
    echo "!! Hành động không hợp lệ: '$ACTION'" >&2
    exit 2
    ;;
esac
