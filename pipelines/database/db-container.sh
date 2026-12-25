#!/usr/bin/env bash
# Mọi việc nặng dồn vào một CPU với ưu tiên thấp, chừa phần còn lại cho dịch vụ chạy cùng máy.
heavy_cpu="$(($(nproc --all) - 1))"
container_limits=(--cpuset-cpus "$heavy_cpu" --cpu-shares 128)
# Áp cho shell hiện tại và mọi tiến trình con, ví dụ JVM Liquibase chạy ngay trong container Jenkins.
limit_current_process() { taskset -cp "$heavy_cpu" "$$" >/dev/null; }

# Chạy một image với thông tin kết nối database đích (Liquibase hoặc công cụ PostgreSQL cùng phiên bản server).
# Giá trị bí mật chỉ đi qua biến môi trường, không nằm trong tham số lệnh.
db_container() {
  local name args=() cid rc=0
  for name in LIQUIBASE_COMMAND_URL LIQUIBASE_COMMAND_USERNAME LIQUIBASE_COMMAND_PASSWORD \
    PGHOST PGPORT PGDATABASE PGUSER PGPASSWORD PGSSLMODE PGCONNECT_TIMEOUT; do
    args+=(--env "$name")
  done
  if [[ "$PGHOST" = host.docker.internal ]]; then
    args+=(--add-host=host.docker.internal:host-gateway)
  fi
  if [[ "$PGSSLMODE" != verify-full ]]; then
    docker run --rm "${container_limits[@]}" "${args[@]}" "$@"
    return
  fi
  # Docker daemon không đọc được đường dẫn trong container Jenkins nên phải sao chép CA vào container.
  cid="$(docker create "${container_limits[@]}" --env PGSSLROOTCERT=/tmp/pg-root.crt "${args[@]}" "$@")" || return 1
  { docker cp "$PGSSLROOTCERT" "$cid:/tmp/pg-root.crt" >/dev/null && docker start -a "$cid"; } || rc=$?
  docker rm -f -v "$cid" >/dev/null 2>&1 || true
  return "$rc"
}
