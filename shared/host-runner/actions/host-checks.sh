#!/usr/bin/env bash
# Các hành động kiểm tra sức khỏe và tài nguyên trên Host Ubuntu và Docker stack.
# Được source từ run-on-host.sh (kế thừa set -euo pipefail, host_ssh, run_on_host, run_host_script_file, DISK_WARN_PCT).

handle_host_check_action() {
  local action="$1"
  case "$action" in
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
      local failed=0
      echo "=== Trạng thái các Docker container ==="
      docker ps -a --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"
      echo

      BAD_CONTAINERS="$({
        docker ps -a --filter "status=restarting" --format '{{.Names}} ({{.Status}})' || true
        docker ps -a --filter "health=unhealthy" --format '{{.Names}} ({{.Status}})' || true
      } | awk 'NF && !seen[$0]++')"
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
      local k3s_rc=0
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
          local nodes_rc=0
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

    nginx-smoke)
      # stub_status (cổng 8404, cho phép dải Docker bridge) không phụ thuộc môi trường prod/local; thử lại vài lần vì nginx vừa reload/tạo lại.
      local code=""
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
  esac
}
