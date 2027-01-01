#!/usr/bin/env bash
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
temp="$(mktemp -d)"
trap 'rm -rf "$temp"' EXIT
mkdir -p "$temp/package/lib" "$temp/target/lib" "$temp/bin"
printf '#!/bin/sh\necho "Liquibase 5.0.2"\n' > "$temp/package/liquibase"
chmod 755 "$temp/package/liquibase"
printf 'fixture driver\n' > "$temp/driver"
tar -czf "$temp/package.tar.gz" -C "$temp/package" .
archive_sha="$(sha256sum "$temp/package.tar.gz" | cut -d ' ' -f 1)"
driver_sha="$(sha256sum "$temp/driver" | cut -d ' ' -f 1)"
cp -a "$temp/package/." "$temp/target/"
cp "$temp/driver" "$temp/target/lib/postgresql-42.7.7.jar"
cat > "$temp/bin/id" <<'EOF'
#!/bin/sh
echo 0
EOF
cat > "$temp/bin/java" <<'EOF'
#!/bin/sh
echo 'openjdk version "17.0.1"' >&2
EOF
cat > "$temp/bin/curl" <<'EOF'
#!/bin/bash
while [ "$#" -gt 0 ]; do
  if [ "$1" = -o ]; then cp "$TEST_ARCHIVE" "$2"; exit; fi
  shift
done
exit 1
EOF
chmod 755 "$temp/bin/"*
export PATH="$temp/bin:$PATH" TEST_ARCHIVE="$temp/package.tar.gz"
sed -e "s@target=\"/opt/liquibase/\$version\"@target=\"$temp/target\"@" \
    -e "s@link='/usr/local/bin/liquibase'@link='$temp/link'@" \
    -e "s@checksum='10356bea9dc57868a57fc3af88ad471f5027d67ad1f5fc88a9c2221401cbae23'@checksum='$archive_sha'@" \
    -e "s@driver_checksum='157963d60ae66d607e09466e8c0cdf8087e9cb20d0159899ffca96bca2528460'@driver_checksum='$driver_sha'@" \
    "$repo/pipelines/common/install-tools/liquibase/install-liquibase.sh" > "$temp/installer"
bash "$temp/installer" > "$temp/log" 2>&1
[ -L "$temp/link" ] && [ "$(readlink "$temp/link")" = "$temp/target/liquibase" ]
rm "$temp/link"
printf 'tampered\n' >> "$temp/target/liquibase"
if bash "$temp/installer" > "$temp/log" 2>&1; then exit 1; fi
[ ! -e "$temp/link" ] && [ ! -L "$temp/link" ]
cp "$temp/package/liquibase" "$temp/target/liquibase"
printf 'tampered\n' >> "$temp/target/lib/postgresql-42.7.7.jar"
if bash "$temp/installer" > "$temp/log" 2>&1; then exit 1; fi
[ ! -e "$temp/link" ] && [ ! -L "$temp/link" ]
echo 'Khôi phục Liquibase: kiểm thử đạt.'
