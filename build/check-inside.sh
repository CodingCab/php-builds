#!/bin/bash
# Runs inside a fresh ubuntu:24.04 container (see check.sh). Installs the package the way a server
# would (apt resolves its dependencies) and checks what a server relies on.
set -uo pipefail

line="$1"
version="$2"
deb="$3"
fail=0
bad() { echo "FAIL: $*"; fail=1; }

export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
if ! apt-get install -y -qq --no-install-recommends "$deb" libfcgi-bin > /tmp/apt-install.log 2>&1; then
  cat /tmp/apt-install.log
  echo "--- the package asks for:"; dpkg-deb -f "$deb" Depends
  echo "FAIL: apt could not install $deb"; exit 1
fi

got=$("php${line}" -r 'echo PHP_VERSION;')
[ "$got" = "$version" ] || bad "php${line} reports ${got}, wanted ${version}"
got=$(php -r 'echo PHP_VERSION;')
[ "$got" = "$version" ] || bad "php (alternative) reports ${got}, wanted ${version}"
[ "$("php${line}" -r 'echo php_ini_loaded_file();')" = "/etc/php/${line}/cli/php.ini" ] || bad "cli php.ini not loaded"
[ "$("php${line}" -r 'echo ini_get("memory_limit");')" = "-1" ] || bad "cli memory_limit is not -1"

mods=$("php${line}" -m)
for m in bcmath bz2 calendar Core ctype curl date dom exif FFI fileinfo filter ftp gd gettext hash iconv igbinary intl json libxml mbstring mysqli mysqlnd openssl pcntl pcre PDO pdo_mysql pdo_pgsql pdo_sqlite Phar posix random readline redis Reflection session shmop SimpleXML sockets sodium SPL sqlite3 standard sysvmsg sysvsem sysvshm tokenizer xml xmlreader xmlwriter xsl "Zend OPcache" zip zlib; do
  grep -qix "$m" <<<"$mods" || bad "extension missing: $m"
done
"php${line}" -r 'exit(gd_info()["WebP Support"] && gd_info()["JPEG Support"] && gd_info()["FreeType Support"] ? 0 : 1);' || bad "gd lacks webp, jpeg or freetype"
"php${line}" -r 'exit(extension_loaded("redis") && class_exists("Redis") ? 0 : 1);' || bad "redis class missing"
"php${line}" -r 'exit(function_exists("igbinary_serialize") ? 0 : 1);' || bad "igbinary missing"
"php${line}" -r 'exit(defined("PASSWORD_ARGON2ID") ? 0 : 1);' || bad "argon2id missing"

# FPM, started as the unit would (no systemd in a container): the socket, a request, the fpm ini.
mkdir -p /run/php /var/www/html
echo '<?php echo "ok ", PHP_VERSION, " ", php_ini_loaded_file(), " opcache=", (int) function_exists("opcache_get_status");' > /var/www/html/check.php
PHP_INI_SCAN_DIR="/etc/php/${line}/fpm/conf.d" "/usr/sbin/php-fpm${line}" --nodaemonize \
  --fpm-config "/etc/php/${line}/fpm/php-fpm.conf" -c "/etc/php/${line}/fpm/php.ini" &
fpm=$!
for _ in $(seq 1 40); do [ -S "/run/php/php${line}-fpm.sock" ] && break; sleep 0.25; done
[ -S "/run/php/php${line}-fpm.sock" ] || bad "FPM did not open /run/php/php${line}-fpm.sock"
answer=$(SCRIPT_FILENAME=/var/www/html/check.php REQUEST_METHOD=GET cgi-fcgi -bind -connect "/run/php/php${line}-fpm.sock" 2>&1 | tail -1)
[ "$answer" = "ok ${version} /etc/php/${line}/fpm/php.ini opcache=1" ] || bad "FPM answered: ${answer}"
kill "$fpm" 2>/dev/null; wait "$fpm" 2>/dev/null

dpkg-query -W -f='${Package} ${Version}\n' "codingcab-php${line}"
[ "$fail" = 0 ] && echo "CHECK OK: PHP ${version} installs and runs on a clean Ubuntu 24.04"
exit "$fail"
