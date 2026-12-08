#!/usr/bin/env bash
# Được source sau khi xác thực hành động; không in credential.
for var in HOST_OPS_HOST HOST_OPS_PORT HOST_OPS_KEY HOST_OPS_USER HOST_OPS_KNOWN_HOST; do
  if [ -z "${!var:-}" ]; then
    echo "!! Thiếu biến $var: job cần credential host-ops-* (xem SETUP_SERVER.md). Không có cơ chế dự phòng nào khác." >&2
    exit 2
  fi
done

KNOWN_HOSTS_FILE="$(mktemp)"
trap 'rm -f "$KNOWN_HOSTS_FILE"' EXIT
if [ "$HOST_OPS_PORT" = "22" ]; then
  printf '%s %s\n' "$HOST_OPS_HOST" "$HOST_OPS_KNOWN_HOST" > "$KNOWN_HOSTS_FILE"
else
  printf '[%s]:%s %s\n' "$HOST_OPS_HOST" "$HOST_OPS_PORT" "$HOST_OPS_KNOWN_HOST" > "$KNOWN_HOSTS_FILE"
fi

host_ssh() {
  local rc=0
  ssh -i "$HOST_OPS_KEY" -o IdentitiesOnly=yes -o BatchMode=yes \
    -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$KNOWN_HOSTS_FILE" \
    -o ConnectTimeout=15 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 \
    -p "$HOST_OPS_PORT" "$HOST_OPS_USER@$HOST_OPS_HOST" "$@" || rc=$?
  if [ "$rc" -eq 255 ]; then
    echo "[THIẾU]  Không kết nối được SSH tới host (kiểm tra mạng, cổng, AllowUsers, host key đã ghim)." >&2
  fi
  return "$rc"
}
