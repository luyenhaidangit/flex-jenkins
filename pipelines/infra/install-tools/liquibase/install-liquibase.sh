#!/usr/bin/env bash
# Cài bản Liquibase đã ghim trên host Ubuntu; không chạy migration.
set -euo pipefail

version='5.0.2'
checksum='10356bea9dc57868a57fc3af88ad471f5027d67ad1f5fc88a9c2221401cbae23'
target="/opt/liquibase/$version"
link='/usr/local/bin/liquibase'
url="https://package.liquibase.com/downloads/dockerhub/official/liquibase-${version}.tar.gz"
driver_version='42.7.7'
driver_checksum='157963d60ae66d607e09466e8c0cdf8087e9cb20d0159899ffca96bca2528460'

if [ "$(id -u)" -ne 0 ]; then
  echo '[THIẾU] Cần quyền root để cài Liquibase trên host.' >&2
  exit 1
fi
if ! command -v java >/dev/null 2>&1; then
  command -v apt-get >/dev/null 2>&1 || { echo '[THIẾU] Không có apt-get để cài OpenJDK 17.' >&2; exit 1; }
  echo '[CÀI] OpenJDK 17 cần thiết cho Liquibase.'
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y --no-install-recommends openjdk-17-jre-headless
fi
java_version="$(java -version 2>&1 | head -n 1 | cut -d '"' -f 2 | cut -d . -f 1)"
[[ "$java_version" =~ ^[0-9]+$ ]] && [ "$java_version" -ge 17 ] || { echo '[THIẾU] Java hiện có không tương thích; Liquibase cần Java 17 trở lên.' >&2; exit 1; }
# Khôi phục trường hợp đã chuyển thư mục nhưng bị ngắt trước khi tạo symlink.
if [ ! -e "$link" ] && [ ! -L "$link" ] && [ -d "$target" ] && [ ! -L "$target" ]; then
  command -v liquibase >/dev/null 2>&1 && { echo '[THIẾU] Liquibase khác đã có trong PATH.' >&2; exit 1; }
  driver="$target/lib/postgresql-${driver_version}.jar"
  [ -f "$driver" ] && [ ! -L "$driver" ] && printf '%s  %s\n' "$driver_checksum" "$driver" | sha256sum --check --status || { echo '[THIẾU] Không thể xác minh driver của bản cài dở.' >&2; exit 1; }
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  curl --fail --location --silent --show-error "$url" -o "$tmp/liquibase.tar.gz"
  printf '%s  %s\n' "$checksum" "$tmp/liquibase.tar.gz" | sha256sum --check --status
  mkdir "$tmp/extracted"
  tar -xzf "$tmp/liquibase.tar.gz" -C "$tmp/extracted"
  mkdir -p "$tmp/extracted/lib"
  install -m 644 "$driver" "$tmp/extracted/lib/postgresql-${driver_version}.jar"
  diff -qr --no-dereference "$tmp/extracted" "$target" >/dev/null || { echo '[THIẾU] Bản cài dở không khớp gói Liquibase đã xác minh.' >&2; exit 1; }
  [ -x "$target/liquibase" ] || { echo '[THIẾU] Liquibase không có quyền thực thi.' >&2; exit 1; }
  ln -s "$target/liquibase" "$link"
  echo '[OK] Đã khôi phục symlink Liquibase từ bản cài đã xác minh.'
  exit 0
fi
if [ -e "$link" ] || [ -L "$link" ] || [ -e "$target" ]; then
  if [ -L "$link" ] && [ "$(readlink "$link")" = "$target/liquibase" ] && [ -x "$target/liquibase" ]; then
    driver="$target/lib/postgresql-${driver_version}.jar"
    if [ -e "$driver" ] || [ -L "$driver" ]; then
      [ ! -L "$driver" ] && printf '%s  %s\n' "$driver_checksum" "$driver" | sha256sum --check --status || { echo '[THIẾU] Driver đã có nhưng không khớp checksum.' >&2; exit 1; }
      echo '[OK] Liquibase và driver đã có sẵn.'
      exit 0
    fi
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    curl --fail --location --silent --show-error "https://jdbc.postgresql.org/download/postgresql-${driver_version}.jar" -o "$tmp/postgresql.jar"
    printf '%s  %s\n' "$driver_checksum" "$tmp/postgresql.jar" | sha256sum --check --status
    install -d -m 755 "$target/lib"
    install -m 644 "$tmp/postgresql.jar" "$driver"
    echo '[OK] Đã bổ sung driver PostgreSQL cho bản Liquibase hiện có.'
    exit 0
  fi
  echo '[THIẾU] Đã có Liquibase hoặc thư mục đích; không tự ghi đè.' >&2
  exit 1
fi
if command -v liquibase >/dev/null 2>&1; then
  echo '[THIẾU] Liquibase đã có trong PATH; không tự ghi đè.' >&2
  exit 1
fi
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl --fail --location --silent --show-error "$url" -o "$tmp/liquibase.tar.gz"
printf '%s  %s\n' "$checksum" "$tmp/liquibase.tar.gz" | sha256sum --check --status
mkdir "$tmp/extracted"
tar -xzf "$tmp/liquibase.tar.gz" -C "$tmp/extracted"
curl --fail --location --silent --show-error "https://jdbc.postgresql.org/download/postgresql-${driver_version}.jar" -o "$tmp/postgresql.jar"
printf '%s  %s\n' "$driver_checksum" "$tmp/postgresql.jar" | sha256sum --check --status
mkdir -p "$tmp/extracted/lib"
install -m 644 "$tmp/postgresql.jar" "$tmp/extracted/lib/postgresql-${driver_version}.jar"
"$tmp/extracted/liquibase" --version
install -d -m 755 /opt/liquibase
mv "$tmp/extracted" "$target"
ln -s "$target/liquibase" "$link"
echo "[OK] Đã cài Liquibase $version tại $target."
