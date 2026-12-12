#!/usr/bin/env bash
# Thực thi từng Stage của job Jenkins infra/host-bootstrap từ bên trong container Jenkins.
# Thao tác lên Host Ubuntu qua SSH bằng tài khoản flex-ops (không phải root, xem setup/05-init-host-ops.sh); chỉ nâng quyền bằng sudo cho các lệnh đã khai báo.
# Cần các biến HOST_OPS_HOST, HOST_OPS_PORT, HOST_OPS_KEY (đường dẫn file khoá riêng), HOST_OPS_USER, HOST_OPS_KNOWN_HOST (do Jenkinsfile cấp từ credential).
# Cách dùng: bash jenkins/host-bootstrap.sh <hành động> [đối số]
# Các giao dịch Compose, Nginx, OpenBao và host ops dùng cùng phần SSH và launcher trên host.

set -euo pipefail

ACTION="${1:?Cách dùng: host-bootstrap.sh <hành động> [đối số]}"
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

# shellcheck source=shared/host-ops/host-ssh.sh
source "$(dirname "${BASH_SOURCE[0]}")/host-ssh.sh"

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

case "$ACTION" in
  git-pull)
    # Cập nhật bản clone flex-environment trên host (launcher root-owned chạy git pull --ff-only bằng chủ sở hữu clone) để swap-apply dùng mã mới nhất.
    pull_rc=0
    host_ssh sudo -n /usr/local/sbin/flex-git-pull </dev/null || pull_rc=$?
    if [ "$pull_rc" -ne 0 ]; then
      if [ "$pull_rc" -ne 255 ]; then
        echo "[THIẾU]  Không cập nhật được bản clone trên host (git pull --ff-only thất bại hoặc 'flex-git-pull' bị từ chối quyền); chạy 'sudo bash setup/05-init-host-ops.sh --check' và 'git -C <clone> status' trên host." >&2
      fi
      exit "$pull_rc"
    fi
    ;;

  memory)
    run_on_host <<'EOF'
set -euo pipefail
. /etc/os-release
echo "=== Thông tin Host ==="
echo "OS     : ${PRETTY_NAME:-Ubuntu} ($(uname -m))"
echo "Kernel : $(uname -r)"
echo "CPU    : $(nproc) core(s)"
echo "Uptime : $(uptime -p 2>/dev/null || uptime)"
echo
echo "=== Tổng quan RAM & Swap (free -h) ==="
free -h
echo
echo "=== Chi tiết /proc/meminfo ==="
grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapCached|SwapTotal|SwapFree|Committed_AS|CommitLimit):' /proc/meminfo || true
if [ -r /proc/pressure/memory ]; then
  echo
  echo "=== Áp lực bộ nhớ PSI (/proc/pressure/memory) ==="
  cat /proc/pressure/memory
fi
echo
echo "=== Top 10 tiến trình chiếm RAM thực (RSS) cao nhất trên Host ==="
ps -eo pid,user,%mem,rss,comm --sort=-rss \
  | awk 'NR==1 {printf "%-8s %-12s %-6s %-10s %s\n", $1, $2, $3, "RSS_MB", $5; next}
         NR<=11 {printf "%-8s %-12s %-6s %-10.1f %s\n", $1, $2, $3, $4/1024, $5}'
EOF
    echo
    echo "=== Bộ nhớ các Docker container đang chạy ==="
    docker stats --no-stream --format "table {{.Name}}\t{{.MemUsage}}\t{{.MemPerc}}" || true
    ;;

  swap-check)
    run_host_script_file "scripts/03-init-swap.sh" --check
    ;;

  swap-apply)
    # Chỉ chạy launcher root-owned đã khai báo trong sudoers (chạy bản 03-init-swap.sh của clone trên host), không stream script từ Jenkins.
    apply_rc=0
    host_ssh sudo -n /usr/local/sbin/flex-init-swap </dev/null || apply_rc=$?
    if [ "$apply_rc" -ne 0 ]; then
      if [ "$apply_rc" -ne 255 ]; then
        echo "[THIẾU]  Thao tác 'flex-init-swap' bị từ chối quyền nâng cấp hoặc thất bại; chạy 'sudo bash setup/05-init-host-ops.sh --check' trên host." >&2
      fi
      exit "$apply_rc"
    fi
    ;;

  disk-check)
    USE_PCT="$(run_on_host <<'EOF'
set -euo pipefail
echo "=== Dung lượng phân vùng gốc (/) trên Host ===" >&2
df -h / >&2
df -P / | awk 'NR==2 {gsub(/%/,"",$5); print $5}'
EOF
)"
    echo
    echo "=== Dung lượng Docker (Images / Containers / Volumes / Build Cache) ==="
    docker system df
    echo
    if [ "${USE_PCT:-0}" -ge "$DISK_WARN_PCT" ]; then
      echo "[CẢNH BÁO] Phân vùng / đã dùng ${USE_PCT}% (>= ngưỡng ${DISK_WARN_PCT}%). Hãy chạy lại job với PRUNE_DOCKER=true." >&2
      exit 1
    fi
    echo "[OK]    Phân vùng / đang dùng ${USE_PCT}% (< ngưỡng ${DISK_WARN_PCT}%)."
    ;;

  disk-prune)
    echo "=== Trước khi dọn cache Docker ==="
    run_on_host <<'EOF'
df -h /
EOF
    docker system df
    echo
    echo ">> Dọn Docker image không dùng cũ hơn 7 ngày (168h) — giữ nguyên toàn bộ volume..."
    docker image prune -f --filter "until=168h"
    echo
    echo ">> Dọn Docker BuildKit cache dư (giữ lại 5 GB mới nhất)..."
    docker builder prune -f --keep-storage=5GB || true
    echo
    echo "=== Sau khi dọn cache Docker ==="
    docker system df
    run_on_host <<'EOF'
df -h /
EOF
    ;;

  health)
    failed=0
    echo "=== Trạng thái các Docker container ==="
    docker ps -a --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"
    echo

    BAD_CONTAINERS="$(docker ps -a --filter "status=restarting" --filter "health=unhealthy" --format '{{.Names}} ({{.Status}})' || true)"
    if [ -n "$BAD_CONTAINERS" ]; then
      echo "[THIẾU]  Phát hiện container bất thường:"
      echo "$BAD_CONTAINERS"
      failed=1
    else
      echo "[OK]    Không có container nào ở trạng thái unhealthy hoặc restarting."
    fi

    # Kiểm tra OpenBao qua mạng nội bộ flex_net.
    BAO_CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 http://openbao:8200/v1/sys/health || true)"
    case "$BAO_CODE" in
      200|429|472|473)
        echo "[OK]    OpenBao: đang hoạt động và đã unseal (HTTP $BAO_CODE)"
        ;;
      503)
        echo "[THIẾU]  OpenBao: đang bị khoá (sealed, HTTP 503) — cần chạy bash scripts/bao-init.sh để unseal"
        failed=1
        ;;
      501)
        echo "[THIẾU]  OpenBao: chưa khởi tạo (uninitialized, HTTP 501)"
        failed=1
        ;;
      *)
        echo "[THIẾU]  OpenBao: không kết nối được http://openbao:8200 trên flex_net (HTTP $BAO_CODE)"
        failed=1
        ;;
    esac

    # Kiểm tra Nginx trên flex_net.
    # Dùng stub_status (cổng 8404, cho phép dải Docker bridge): không phụ thuộc môi trường prod/local, khác /healthz chỉ có trong site HTTPS và bị `return 444` khi gọi bằng host lạ qua cổng 8080.
    NGINX_CODE="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 http://nginx:8404/stub_status || true)"
    if [ "$NGINX_CODE" = "200" ]; then
      echo "[OK]    Nginx: stub_status phản hồi HTTP 200"
    else
      echo "[THIẾU]  Nginx: http://nginx:8404/stub_status trả mã HTTP $NGINX_CODE"
      failed=1
    fi

    # Kiểm tra cluster k3s trên Host (nếu máy chủ có cài k3s). Service không cần root; chỉ đọc node cần một lệnh sudo cố định.
    k3s_rc=0
    run_on_host <<'EOF' || k3s_rc=$?
set -euo pipefail
if [ ! -x /usr/local/bin/k3s ]; then
  echo "[INFO]  k3s chưa cài trên host này (bỏ qua)."
  exit 3
fi
if ! systemctl is-active --quiet k3s; then
  echo "[THIẾU]  k3s đã cài nhưng service k3s không chạy."
  exit 1
fi
echo "[OK]    Service k3s đang chạy:"
EOF
    case "$k3s_rc" in
      3) ;;
      0)
        nodes_rc=0
        NODES="$(host_ssh sudo -n /usr/local/bin/k3s kubectl get nodes -o wide </dev/null)" || nodes_rc=$?
        if [ "$nodes_rc" -ne 0 ]; then
          if [ "$nodes_rc" -ne 255 ]; then
            echo "[THIẾU]  Thao tác 'k3s kubectl get nodes' bị từ chối quyền nâng cấp; chạy 'sudo bash setup/05-init-host-ops.sh --check' trên host." >&2
          fi
          failed=1
        else
          echo "$NODES"
          if echo "$NODES" | awk 'NR>1 && $2 !~ /^Ready(,|$)/ {found=1} END {exit !found}'; then
            echo "[THIẾU]  Có node k3s chưa ở trạng thái Ready."
            failed=1
          fi
        fi
        ;;
      *) failed=1 ;;
    esac

    exit "$failed"
    ;;

  nginx-reload|nginx-recreate)
    # Chỉ chạy launcher root-owned đã khai báo trong sudoers (chạy jenkins/nginx-deploy-host.sh của clone bằng chủ sở hữu clone).
    deploy_rc=0
    host_ssh sudo -n /usr/local/sbin/flex-nginx-deploy "${ACTION#nginx-}" </dev/null || deploy_rc=$?
    if [ "$deploy_rc" -ne 0 ]; then
      if [ "$deploy_rc" -ne 255 ]; then
        echo "[THIẾU]  Thao tác 'flex-nginx-deploy ${ACTION#nginx-}' thất bại hoặc bị từ chối quyền; xem log phía trên, chạy 'sudo bash setup/05-init-host-ops.sh --check' trên host." >&2
      fi
      exit "$deploy_rc"
    fi
    ;;

  ops-check|ops-apply)
    # Launcher root-owned chạy lại setup/05-init-host-ops.sh của clone (check = --check, apply = --keep-key); output không chứa khoá riêng.
    ops_rc=0
    host_ssh sudo -n /usr/local/sbin/flex-host-ops "${ACTION#ops-}" </dev/null || ops_rc=$?
    if [ "$ops_rc" -ne 0 ]; then
      if [ "$ops_rc" -ne 255 ]; then
        echo "[THIẾU]  Thao tác 'flex-host-ops ${ACTION#ops-}' thất bại hoặc chưa được cài; lần đầu phải chạy tay 'sudo bash setup/05-init-host-ops.sh --keep-key' trên host (xem SETUP_SERVER.md)." >&2
      fi
      exit "$ops_rc"
    fi
    ;;

  openbao-run)
    # Chỉ chạy launcher root-owned đã khai báo trong sudoers (chạy scripts/openbao-sync.sh của clone bằng root); token đồng bộ nằm trên host, Jenkins không giữ và không in ra.
    sync_rc=0
    host_ssh sudo -n /usr/local/sbin/flex-openbao-sync </dev/null || sync_rc=$?
    if [ "$sync_rc" -ne 0 ]; then
      if [ "$sync_rc" -ne 255 ]; then
        echo "[THIẾU]  Thao tác 'flex-openbao-sync' thất bại hoặc bị từ chối quyền; xem log phía trên. Chưa cài launcher thì chạy job infra/host-ops-sync (APPLY=true) hoặc 'sudo bash setup/05-init-host-ops.sh --keep-key' trên host." >&2
      fi
      exit "$sync_rc"
    fi
    ;;

  check-liquibase)
    run_on_host <<'EOF'
set -euo pipefail
for cmd in curl tar sha256sum; do
  command -v "$cmd" >/dev/null || { echo "[THIẾU] Thiếu $cmd trên host." >&2; exit 1; }
done
if command -v java >/dev/null 2>&1; then
  java_version="$(java -version 2>&1 | head -n 1 | cut -d '"' -f 2 | cut -d . -f 1)"
  [[ "$java_version" =~ ^[0-9]+$ ]] && [ "$java_version" -ge 17 ] || { echo '[THIẾU] Java hiện có không tương thích; Liquibase cần Java 17 trở lên.' >&2; exit 1; }
else
  command -v apt-get >/dev/null || { echo '[THIẾU] Cần apt-get để cài OpenJDK 17.' >&2; exit 1; }
  echo '[THIẾU] Java chưa có; bước cài Liquibase sẽ cài OpenJDK 17.'
fi
sudo -n -l /usr/local/sbin/flex-host-transaction install-liquibase >/dev/null
target=/opt/liquibase/5.0.2
link=/usr/local/bin/liquibase
if [ -e "$link" ] || [ -L "$link" ] || [ -e "$target" ]; then
  [ -L "$link" ] && [ "$(readlink "$link")" = "$target/liquibase" ] && [ -x "$target/liquibase" ] || { echo '[THIẾU] Xung đột bản cài Liquibase.' >&2; exit 1; }
elif command -v liquibase >/dev/null 2>&1; then
  echo '[THIẾU] Liquibase khác đã có trong PATH.' >&2; exit 1
fi
echo '[OK] Đã kiểm tra điều kiện host; launcher xác minh checksum khi cài.'
EOF
    ;;
  verify-liquibase)
    run_on_host <<'EOF'
set -euo pipefail
link=/usr/local/bin/liquibase
target=/opt/liquibase/5.0.2
driver="$target/lib/postgresql-42.7.7.jar"
[ -L "$link" ] && [ "$(readlink "$link")" = "$target/liquibase" ] && [ -x "$link" ]
printf '%s  %s\n' '157963d60ae66d607e09466e8c0cdf8087e9cb20d0159899ffca96bca2528460' "$driver" | sha256sum --check --status
output="$("$link" --version 2>&1)"
printf '%s\n' "$output"
printf '%s\n' "$output" | grep -F '5.0.2' >/dev/null
printf '%s\n' "$output" | grep -F 'postgresql-42.7.7.jar' >/dev/null
echo '[OK] Đã xác minh Liquibase và driver PostgreSQL trên classpath.'
EOF
    ;;
  install-liquibase)
    host_ssh sudo -n /usr/local/sbin/flex-host-transaction install-liquibase < pipelines/infra/install-tools/install-liquibase.sh
    ;;

  compose-deploy|nginx-deploy|nginx-apply|openbao-sync|workstation-sync|ops-sync|bootstrap)
    transaction_rc=0
    host_ssh sudo -n /usr/local/sbin/flex-host-transaction "$ACTION" "$@" </dev/null || transaction_rc=$?
    if [ "$transaction_rc" -ne 0 ] && [ "$transaction_rc" -ne 255 ]; then
      echo "[THIẾU] Giao dịch $ACTION thất bại (mã $transaction_rc). Kiểm tra bước lỗi phía trên và launcher trên host." >&2
    fi
    exit "$transaction_rc"
    ;;

  nginx-smoke)
    # stub_status (cổng 8404, cho phép dải Docker bridge) không phụ thuộc môi trường prod/local; thử lại vài lần vì nginx vừa reload/tạo lại.
    code=""
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 5 http://nginx:8404/stub_status || true)"
      [ "$code" = "200" ] && break
      sleep 3
    done
    if [ "$code" != "200" ]; then
      echo "[THIẾU]  Nginx: http://nginx:8404/stub_status trả mã HTTP ${code:-không kết nối được} sau 30 giây." >&2
      exit 1
    fi
    echo "[OK]    Nginx: stub_status phản hồi HTTP 200"
    ;;

  *)
    echo "!! Hành động không hợp lệ: '$ACTION'" >&2
    exit 2
    ;;
esac
