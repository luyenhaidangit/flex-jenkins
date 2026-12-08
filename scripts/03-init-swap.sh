#!/usr/bin/env bash
# Kiểm tra bộ nhớ Host Ubuntu (RAM, Swap, đĩa, top tiến trình/container) và cấu hình Swap 4 GiB bền vững qua reboot.
# Cách dùng: sudo bash setup/03-init-swap.sh            # kiểm tra bộ nhớ, thiếu thì tạo /swapfile 4 GiB + /etc/fstab + vm.swappiness=10
#            bash setup/03-init-swap.sh --check         # chỉ đọc và in báo cáo bộ nhớ/swap, không thay đổi gì (exit 1 nếu chưa đạt)
# Biến môi trường tuỳ chọn: SWAP_FILE (mặc định /swapfile), SWAP_SIZE_MB (mặc định 4096), SWAPPINESS (mặc định 10).
# Chạy lại nhiều lần an toàn (idempotent). Trên WSL2 chỉ in báo cáo bộ nhớ, không tạo /swapfile (WSL2 quản lý qua .wslconfig).
# Tương thích k3s: k3s mặc định đặt --fail-swap-on=false cho kubelet nên bật Swap trên host không chặn k3s khởi động.

set -euo pipefail

CHECK_ONLY=""
case "${1:-}" in
  "") ;;
  --check) CHECK_ONLY=1 ;;
  *) echo "!! Tham số không hợp lệ: '$1' (chỉ nhận --check)." >&2; exit 2 ;;
esac

SWAP_FILE="${SWAP_FILE:-/swapfile}"
SWAP_SIZE_MB="${SWAP_SIZE_MB:-4096}"
SWAPPINESS="${SWAPPINESS:-10}"
SYSCTL_FILE="/etc/sysctl.d/99-flex-swap.conf"
MIN_FREE_AFTER_MB=2048 # Giữ tối thiểu 2 GiB trống trên phân vùng sau khi cấp phát swapfile.
TARGET_MIN_MB=$(( SWAP_SIZE_MB - 16 )) # Trừ hao phần header của mkswap (~4 KiB..vài MiB khi quy đổi).

if [[ ! "$SWAP_SIZE_MB" =~ ^[0-9]+$ ]] || [ "$SWAP_SIZE_MB" -lt 512 ]; then
  echo "!! SWAP_SIZE_MB không hợp lệ: '$SWAP_SIZE_MB' (cần số nguyên >= 512)." >&2
  exit 2
fi
if [[ ! "$SWAPPINESS" =~ ^[0-9]+$ ]] || [ "$SWAPPINESS" -gt 100 ]; then
  echo "!! SWAPPINESS không hợp lệ: '$SWAPPINESS' (cần số nguyên 0..100)." >&2
  exit 2
fi

if [ "$(id -u)" -eq 0 ]; then
  SUDO=""
else
  SUDO="sudo"
fi

MISSING=0
ok()    { echo "[OK]    $1"; }
todo()  { echo "[THIẾU]  $1"; MISSING=1; }
doing() { echo ">> $1"; }

is_wsl() { grep -qi microsoft /proc/version 2>/dev/null; }

print_memory_report() {
  local title="$1"
  local swap_parent
  swap_parent="$(dirname "$SWAP_FILE")"

  echo "============================================================"
  echo " $title"
  echo "============================================================"
  echo "--- Tổng quan RAM & Swap (free -h) ---"
  free -h
  echo
  echo "--- Chi tiết /proc/meminfo chính ---"
  grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached|SwapCached|SwapTotal|SwapFree|Dirty|Committed_AS|CommitLimit):' /proc/meminfo || true
  if [ -r /proc/pressure/memory ]; then
    echo
    echo "--- Áp lực bộ nhớ PSI (/proc/pressure/memory) ---"
    cat /proc/pressure/memory
  fi
  echo
  echo "--- Thiết bị / File Swap đang kích hoạt ---"
  if [ -n "$(swapon --noheadings 2>/dev/null)" ]; then
    swapon --show
  else
    echo "(chưa có swap nào đang bật)"
  fi
  echo
  echo "--- Dung lượng phân vùng chứa $swap_parent ---"
  df -h "$swap_parent"
  echo
  echo "--- Top 10 tiến trình chiếm RAM thực (RSS) cao nhất ---"
  ps -eo pid,user,%mem,rss,comm --sort=-rss \
    | awk 'NR==1 {printf "%-8s %-12s %-6s %-10s %s\n", $1, $2, $3, "RSS_MB", $5; next}
           NR<=11 {printf "%-8s %-12s %-6s %-10.1f %s\n", $1, $2, $3, $4/1024, $5}'
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    echo
    echo "--- Bộ nhớ các Docker container đang chạy ---"
    docker stats --no-stream --format "table {{.Name}}\t{{.MemUsage}}\t{{.MemPerc}}" || true
  fi
  echo "============================================================"
  echo
}

# --- 1. OS & Báo cáo hiện trạng bộ nhớ -----------------------------------
. /etc/os-release
if [ "${ID:-}" != "ubuntu" ]; then
  echo "!! Script chỉ hỗ trợ Ubuntu (phát hiện: ${ID:-unknown})." >&2
  exit 1
fi
ok "Ubuntu ${VERSION_ID:-?} $(dpkg --print-architecture)"

if [ -z "${SKIP_MEMORY_REPORT:-}" ]; then
  print_memory_report "BÁO CÁO BỘ NHỚ HOST UBUNTU (TRƯỚC KHI KIỂM TRA/CẤU HÌNH)"
fi

if is_wsl; then
  echo "[BỎ QUA] Phát hiện môi trường WSL2: Swap của WSL2 được quản lý qua .wslconfig trên Windows, không tạo $SWAP_FILE trong Linux."
  exit 0
fi

# --- 2. Dung lượng Swap đang kích hoạt -----------------------------------
SWAP_TOTAL_KB="$(awk '/^SwapTotal:/ {print $2}' /proc/meminfo)"
SWAP_TOTAL_MB=$(( SWAP_TOTAL_KB / 1024 ))
CHANGED=0

if [ "$SWAP_TOTAL_MB" -ge "$TARGET_MIN_MB" ]; then
  ok "Swap đang bật đạt yêu cầu: ${SWAP_TOTAL_MB} MiB (mục tiêu: ${SWAP_SIZE_MB} MiB)"
elif [ -n "$CHECK_ONLY" ]; then
  todo "Swap đang bật (${SWAP_TOTAL_MB} MiB) thấp hơn mục tiêu ${SWAP_SIZE_MB} MiB"
else
  SWAP_PARENT="$(dirname "$SWAP_FILE")"
  AVAIL_MB="$(df -Pm "$SWAP_PARENT" | awk 'NR==2 {print $4}')"
  EXISTING_FILE_MB=0
  if $SUDO test -f "$SWAP_FILE"; then
    EXISTING_BYTES="$($SUDO stat -c '%s' "$SWAP_FILE")"
    EXISTING_FILE_MB=$(( EXISTING_BYTES / 1024 / 1024 ))
  fi
  NEEDED_EXTRA_MB=$(( SWAP_SIZE_MB - EXISTING_FILE_MB ))
  [ "$NEEDED_EXTRA_MB" -lt 0 ] && NEEDED_EXTRA_MB=0

  if [ $(( AVAIL_MB - NEEDED_EXTRA_MB )) -lt "$MIN_FREE_AFTER_MB" ]; then
    echo "!! Không đủ ổ đĩa trống tại $SWAP_PARENT: còn ${AVAIL_MB} MiB, cần thêm ${NEEDED_EXTRA_MB} MiB cho swap và giữ tối thiểu ${MIN_FREE_AFTER_MB} MiB dự phòng." >&2
    exit 1
  fi

  if swapon --noheadings --raw --show=NAME 2>/dev/null | grep -Fxq "$SWAP_FILE"; then
    MEM_AVAIL_KB="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)"
    SWAP_FREE_KB="$(awk '/^SwapFree:/ {print $2}' /proc/meminfo)"
    SWAP_USED_KB=$(( SWAP_TOTAL_KB - SWAP_FREE_KB ))
    if [ "$MEM_AVAIL_KB" -le $(( SWAP_USED_KB + 262144 )) ]; then
      echo "!! Không đủ RAM khả dụng ($((MEM_AVAIL_KB / 1024)) MiB) để dồn dữ liệu từ $SWAP_FILE cũ ($((SWAP_USED_KB / 1024)) MiB) trước khi tạo lại." >&2
      exit 1
    fi
    doing "Tắt tạm swap cũ tại $SWAP_FILE..."
    $SUDO swapoff "$SWAP_FILE"
  fi

  FS_TYPE="$(df -PT "$SWAP_PARENT" | awk 'NR==2 {print $2}')"
  $SUDO rm -f "$SWAP_FILE"
  if [ "$FS_TYPE" = "btrfs" ]; then
    doing "Tạo swapfile Btrfs ${SWAP_SIZE_MB} MiB tại $SWAP_FILE..."
    $SUDO btrfs filesystem mkswapfile --size "${SWAP_SIZE_MB}m" "$SWAP_FILE"
  else
    doing "Cấp phát ${SWAP_SIZE_MB} MiB cho $SWAP_FILE bằng dd (filesystem: $FS_TYPE)..."
    $SUDO dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$SWAP_SIZE_MB" status=progress
  fi

  doing "Đặt quyền 0600, định dạng mkswap và kích hoạt $SWAP_FILE..."
  $SUDO chown root:root "$SWAP_FILE"
  $SUDO chmod 600 "$SWAP_FILE"
  $SUDO mkswap "$SWAP_FILE" >/dev/null
  $SUDO swapon "$SWAP_FILE"
  CHANGED=1
  ok "Đã tạo và kích hoạt $SWAP_FILE (${SWAP_SIZE_MB} MiB)"
fi

# --- 3. Quyền truy cập & bền vững trong /etc/fstab -----------------------
if swapon --noheadings --raw --show=NAME 2>/dev/null | grep -Fxq "$SWAP_FILE"; then
  FILE_META="$(stat -c '%a %u:%g' "$SWAP_FILE")"
  if [ "$FILE_META" = "600 0:0" ]; then
    ok "Quyền $SWAP_FILE an toàn ($FILE_META)"
  elif [ -n "$CHECK_ONLY" ]; then
    todo "Quyền $SWAP_FILE chưa chuẩn ($FILE_META, cần 600 0:0)"
  else
    doing "Chỉnh lại chủ sở hữu root:root và quyền 0600 cho $SWAP_FILE..."
    $SUDO chown root:root "$SWAP_FILE"
    $SUDO chmod 600 "$SWAP_FILE"
    CHANGED=1
    ok "Đã đặt quyền 600 0:0 cho $SWAP_FILE"
  fi

  if grep -Eq "^[[:space:]]*${SWAP_FILE}[[:space:]]+" /etc/fstab; then
    ok "$SWAP_FILE đã có trong /etc/fstab"
  elif [ -n "$CHECK_ONLY" ]; then
    todo "$SWAP_FILE chưa được khai báo trong /etc/fstab (sẽ mất sau khi reboot)"
  else
    doing "Ghi $SWAP_FILE vào /etc/fstab..."
    printf '%s none swap sw 0 0\n' "$SWAP_FILE" | $SUDO tee -a /etc/fstab >/dev/null
    CHANGED=1
    ok "Đã thêm $SWAP_FILE vào /etc/fstab"
  fi
elif [ "$SWAP_TOTAL_MB" -ge "$TARGET_MIN_MB" ]; then
  # Máy chủ đang dùng phân vùng swap riêng (ví dụ /dev/sda2) thay vì /swapfile.
  if grep -Eq '^[[:space:]]*[^#]+[[:space:]]+swap[[:space:]]+' /etc/fstab; then
    ok "Phân vùng swap hiện có đã được khai báo trong /etc/fstab"
  else
    todo "Swap đang bật nhưng chưa thấy mục swap tương ứng trong /etc/fstab"
  fi
fi

# --- 4. Tinh chỉnh vm.swappiness -----------------------------------------
CURRENT_SWAPPINESS="$(sysctl -n vm.swappiness 2>/dev/null || echo "")"
PERSISTED_OK=""
if [ -f "$SYSCTL_FILE" ] && grep -Eq "^[[:space:]]*vm\.swappiness[[:space:]]*=[[:space:]]*${SWAPPINESS}[[:space:]]*$" "$SYSCTL_FILE"; then
  PERSISTED_OK=1
fi

if [ "$CURRENT_SWAPPINESS" = "$SWAPPINESS" ] && [ -n "$PERSISTED_OK" ]; then
  ok "vm.swappiness=${SWAPPINESS} (đã áp dụng và lưu tại $SYSCTL_FILE)"
elif [ -n "$CHECK_ONLY" ]; then
  todo "vm.swappiness hiện tại là '${CURRENT_SWAPPINESS:-?}' hoặc chưa lưu tại $SYSCTL_FILE (mục tiêu: ${SWAPPINESS})"
else
  doing "Cấu hình vm.swappiness=${SWAPPINESS} tại $SYSCTL_FILE..."
  printf '# Giữ dịch vụ trong RAM, chỉ swap khi tải đỉnh (ví dụ CI build).\nvm.swappiness=%s\n' "$SWAPPINESS" \
    | $SUDO tee "$SYSCTL_FILE" >/dev/null
  $SUDO chmod 644 "$SYSCTL_FILE"
  $SUDO sysctl -p "$SYSCTL_FILE" >/dev/null
  CHANGED=1
  ok "Đã áp dụng vm.swappiness=$(sysctl -n vm.swappiness)"
fi

# --- 5. Kết quả sau cùng -------------------------------------------------
if [ "$CHANGED" -eq 1 ]; then
  echo
  print_memory_report "BÁO CÁO BỘ NHỚ HOST UBUNTU (SAU KHI CẤU HÌNH)"
fi

if [ "$MISSING" -ne 0 ]; then
  if [ -n "$CHECK_ONLY" ]; then
    echo ">> Chưa đạt đủ cấu hình Swap. Chạy 'sudo bash setup/03-init-swap.sh' để thiết lập." >&2
  fi
  exit 1
fi
echo ">> Hoàn tất kiểm tra bộ nhớ & Swap (${SWAP_SIZE_MB} MiB, vm.swappiness=${SWAPPINESS})."
