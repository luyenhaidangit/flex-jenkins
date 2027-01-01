#!/usr/bin/env bash
# Các hành động kiểm tra, cài đặt và xác minh Liquibase trên Host Ubuntu.
# Thực thi từ Jenkins với credential host-ops; dùng kết nối SSH chung.

handle_liquibase_action() {
  local action="$1"
  case "$action" in
    check-liquibase)
      run_on_host <<'EOF'
set -euo pipefail
for cmd in curl tar sha256sum diff; do
  command -v "$cmd" >/dev/null || { echo "[THIẾU] Thiếu $cmd trên host." >&2; exit 1; }
done
if command -v java >/dev/null 2>&1; then
  java_version="$(java -version 2>&1 | head -n 1 | cut -d '"' -f 2 | cut -d . -f 1)"
  [[ "$java_version" =~ ^[0-9]+$ ]] && [ "$java_version" -ge 17 ] || { echo '[THIẾU] Liquibase cần Java 17 trở lên.' >&2; exit 1; }
else
  command -v apt-get >/dev/null || { echo '[THIẾU] Cần apt-get để cài OpenJDK 17.' >&2; exit 1; }
  echo '[THIẾU] Chưa có Java; bước cài sẽ cài OpenJDK 17.'
fi
sudo -n -l /usr/local/sbin/flex-host-transaction install-liquibase >/dev/null
target=/opt/liquibase/5.0.2
link=/usr/local/bin/liquibase
if [ -e "$link" ] || [ -L "$link" ]; then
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
      host_ssh sudo -n /usr/local/sbin/flex-host-transaction install-liquibase < pipelines/common/install-tools/liquibase/install-liquibase.sh
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  [ "$#" -eq 1 ] || { echo '[THIẾU] Cần đúng một hành động Liquibase.' >&2; exit 2; }
  case "$1" in
    check-liquibase|install-liquibase|verify-liquibase) ;;
    *) echo "[THIẾU] Hành động Liquibase không hợp lệ: $1" >&2; exit 2 ;;
  esac
  # shellcheck source=shared/host-runner/host-ssh.sh
  source "$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)/shared/host-runner/host-ssh.sh"
  run_on_host() { host_ssh bash -s --; }
  handle_liquibase_action "$1"
fi
