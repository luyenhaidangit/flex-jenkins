#!/usr/bin/env bash
# Sao lưu database đích rồi khôi phục thử vào PostgreSQL tạm. In JSON mô tả bản sao lưu ra stdout.
# Cách dùng: backup.sh <thư-mục> <commit12>; cần biến PG* của đích và POSTGRES_IMAGE.
set -euo pipefail
umask 077

dir="${1:?}" label="${2:?}" keep=5
image="${POSTGRES_IMAGE:?}"
source "$(dirname "${BASH_SOURCE[0]}")/db-container.sh"
die() { printf 'LỖI: %s\n' "$*" >&2; exit 1; }
query() { psql -w -XAt -v ON_ERROR_STOP=1 -c "$1"; }

mkdir -p "$dir"
file="$(date -u +%Y%m%dT%H%M%SZ)-$label.dump"
partial="$dir/.$file.partial"
restore="flex-db-restore-$$-${RANDOM}"
cleanup() {
  rm -f -- "$partial"
  # -v: volume của bản khôi phục thử chứa dữ liệu thật, không được để lại trên đĩa.
  docker rm -f -v "$restore" >/dev/null 2>&1 || true
}
trap cleanup EXIT

need_kb=$(($(query "SELECT pg_database_size(current_database())") * 2 / 1024 + 1024 * 1024))
free_kb="$(df -Pk "$dir" | awk 'NR == 2 { print $4 }')"
[ "$free_kb" -ge "$need_kb" ] || die "Không đủ chỗ trống để sao lưu: cần ${need_kb} KB, còn ${free_kb} KB."

expected=0
if [ "$(query "SELECT to_regclass('public.databasechangelog') IS NOT NULL")" = t ]; then
  expected="$(query "SELECT filename || '::' || id || '::' || author FROM public.databasechangelog" | wc -l)"
fi

# Dùng client cùng phiên bản server: pg_dump mới hơn sinh lệnh mà server cũ không hiểu khi khôi phục.
db_container "$image" pg_dump -Fc > "$partial" || die "Không tạo được bản sao lưu."
[ -s "$partial" ] || die "Bản sao lưu rỗng."

export POSTGRES_PASSWORD="$RANDOM$RANDOM$RANDOM"
docker run -d --rm "${container_limits[@]}" --name "$restore" --network none -e POSTGRES_PASSWORD "$image" >/dev/null || die "Không tạo được PostgreSQL tạm."
for attempt in {1..60}; do
  # TCP chỉ mở sau khi khởi tạo xong; socket mở sớm hơn trong lúc init.
  if docker exec "$restore" pg_isready -h 127.0.0.1 -U postgres >/dev/null 2>&1; then break; fi
  [ "$attempt" -lt 60 ] || die "PostgreSQL tạm không sẵn sàng để khôi phục thử."
  sleep 1
done
docker exec "$restore" createdb -U postgres restored >/dev/null || die "Không tạo được database tạm."
docker exec -i "$restore" pg_restore -U postgres -d restored --no-owner --no-privileges --exit-on-error < "$partial" >&2 \
  || die "Bản sao lưu không khôi phục thử được."
if [ "$expected" -gt 0 ]; then
  actual="$(docker exec "$restore" psql -U postgres -d restored -XAt -c 'SELECT count(*) FROM public.databasechangelog')"
  [ "$actual" -eq "$expected" ] || die "Bản sao lưu khôi phục thử thiếu lịch sử: $actual/$expected changeset."
fi

mv -- "$partial" "$dir/$file"
(cd "$dir" && sha256sum "$file" > "$file.sha256")

mapfile -t backups < <(find "$dir" -maxdepth 1 -name '*.dump' -printf '%f\n' | LC_ALL=C sort -r)
for old in "${backups[@]:keep}"; do rm -f -- "$dir/$old" "$dir/$old.sha256"; done

jq -cn --arg file "$file" --arg sha256 "$(cut -d' ' -f1 "$dir/$file.sha256")" '{file:$file,sha256:$sha256}'
