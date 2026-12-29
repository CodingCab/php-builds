#!/bin/bash
# Build one PHP release from the signed php.net source and package it as a .deb for Ubuntu 24.04.
#
#   sudo build/build.sh <line> <version> <sha256-of-tar.xz> <asset-file-name>
#
# Runs as root on a throwaway builder (a GitHub Actions runner). Leaves in dist/:
#   <asset>       the package, e.g. codingcab-php8.3_8.3.38-1_amd64.deb
#   SHA256SUMS    its checksum
#   build.log     everything this script printed
#   RELEASE.md    the notes for the GitHub release
#
# What the package installs: PHP under /opt/php-X.Y, laid out the way Debian's packages are so the
# panel, nginx and people find nothing new: /usr/bin/phpX.Y, /usr/sbin/php-fpmX.Y, "php" through
# update-alternatives, /etc/php/X.Y/{cli,fpm}/php.ini, /etc/php/X.Y/fpm/php-fpm.conf and
# pool.d/www.conf on /run/php/phpX.Y-fpm.sock, mods-available with conf.d links, and the systemd
# unit phpX.Y-fpm.service.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD

line="$1"
version="$2"
sha256="$3"
asset="$4"
revision=$(jq -r '.revision' versions.json)
prefix="/opt/php-${line}"
etc="/etc/php/${line}"
work=$(mktemp -d /tmp/php-build-XXXXXX)
mkdir -p dist
exec > >(tee "dist/build.log") 2>&1
echo "== PHP ${version} (line ${line}) -> ${asset}, $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# ---- build tools and the libraries the extensions are built against ---------------------------
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq --no-install-recommends \
  build-essential autoconf bison re2c pkg-config gnupg curl xz-utils ca-certificates dpkg-dev jq \
  libxml2-dev libsqlite3-dev libcurl4-openssl-dev libssl-dev libonig-dev libzip-dev libpng-dev \
  libjpeg-dev libwebp-dev libfreetype-dev libicu-dev libreadline-dev libsodium-dev libxslt1-dev \
  libffi-dev zlib1g-dev libbz2-dev libsystemd-dev libargon2-dev libpcre2-dev >/dev/null

# ---- the source: php.net's tarball, its sha256 (from php.net's release feed), its signature ----
cd "$work"
curl -fsSL --retry 3 -o php.tar.xz "https://www.php.net/distributions/php-${version}.tar.xz"
curl -fsSL --retry 3 -o php.tar.xz.asc "https://www.php.net/distributions/php-${version}.tar.xz.asc"
echo "${sha256}  php.tar.xz" | sha256sum -c -

export GNUPGHOME
GNUPGHOME=$(mktemp -d)
chmod 700 "$GNUPGHOME"
for key in "$root"/keys/*.asc; do gpg --quiet --import "$key"; done
gpg --status-file "$work/gpg.status" --verify php.tar.xz.asc php.tar.xz
# VALIDSIG: ... <sig fingerprint> ... <primary key fingerprint> (the 12th field with "[GNUPG:]")
signer=$(awk '$2 == "VALIDSIG" {print $12}' "$work/gpg.status")
if [ -z "$signer" ]; then
  echo "no valid signature on php-${version}.tar.xz" >&2
  exit 1
fi
if ! grep -qE "^${line//./\\.} ${signer}( |$)" "$root/keys/ALLOWED"; then
  echo "php-${version}.tar.xz is signed by ${signer}, which is not a release manager of PHP ${line} (keys/ALLOWED)" >&2
  exit 1
fi
who=$(awk -v f="$signer" -v l="$line" '$1 == l && $2 == f {$1 = ""; $2 = ""; print}' "$root/keys/ALLOWED" | xargs)
echo "signature OK: ${signer} (${who})"

# ---- compile -----------------------------------------------------------------------------------
# From PHP 8.5 opcache is part of the binary: no --enable-opcache, no opcache.so, no ini line.
opcache_flag="--enable-opcache"
[ "$(printf '%s\n' 8.5 "$line" | sort -V | head -1)" = 8.5 ] && opcache_flag=""
tar -xJf php.tar.xz
cd "php-${version}"
./configure \
  --prefix="$prefix" \
  --with-config-file-path="${etc}/cli" \
  --with-config-file-scan-dir="${etc}/cli/conf.d" \
  --enable-cli --disable-cgi --disable-phpdbg --without-pear \
  --enable-fpm --with-fpm-user=www-data --with-fpm-group=www-data --with-fpm-systemd \
  --with-openssl --with-zlib --with-bz2 --with-curl --with-sodium --with-readline --with-libxml \
  --with-xsl --with-zip --with-ffi --with-gettext --with-password-argon2 --with-external-pcre \
  --with-mysqli=mysqlnd --with-pdo-mysql=mysqlnd --with-pdo-sqlite --with-sqlite3 \
  --enable-gd --with-jpeg --with-webp --with-freetype \
  --enable-bcmath --enable-calendar --enable-exif --enable-ftp --enable-intl --enable-mbstring \
  $opcache_flag --enable-pcntl --enable-shmop --enable-sockets --enable-sysvmsg --enable-sysvsem \
  --enable-sysvshm \
  > "$work/configure.log"
make -j"$(nproc)" > "$work/make.log"
make install > "$work/install.log"
echo "compiled: $("$prefix/bin/php" -v | head -1)"

# ---- the two PECL extensions the fleet runs, from their GitHub source at the pinned refs -------
# versions.json .extensions holds the tag for every line; .extensions_by_line["X.Y"] overrides it
# for a line that needs a newer tag or commit (igbinary has no release yet that builds on 8.5/8.6).
ext_version() { jq -r --arg l "$line" ".extensions_by_line[\$l].$1 // .extensions.$1" "$root/versions.json"; }
igbinary_version=$(ext_version igbinary)
redis_version=$(ext_version redis)
for ext in igbinary redis; do
  case "$ext" in
    igbinary) ver="$igbinary_version"; url="https://github.com/igbinary/igbinary/archive/${ver}.tar.gz" ;;
    redis)    ver="$redis_version";    url="https://github.com/phpredis/phpredis/archive/${ver}.tar.gz" ;;
  esac
  mkdir -p "$work/$ext"
  curl -fsSL --retry 3 "$url" | tar -xz -C "$work/$ext" --strip-components=1
  (
    cd "$work/$ext"
    "$prefix/bin/phpize" > /dev/null
    extra=""
    [ "$ext" = redis ] && extra="--enable-redis-igbinary"
    ./configure --with-php-config="$prefix/bin/php-config" $extra > /dev/null
    make -j"$(nproc)" > /dev/null
    make install > /dev/null
  )
  echo "built ${ext} ${ver}"
done

# ---- the package tree --------------------------------------------------------------------------
pkg="$work/pkg"
mkdir -p "$pkg$prefix" "$pkg$etc/cli/conf.d" "$pkg$etc/fpm/conf.d" "$pkg$etc/fpm/pool.d" \
  "$pkg$etc/mods-available" "$pkg/usr/bin" "$pkg/usr/sbin" "$pkg/lib/systemd/system" \
  "$pkg/etc/logrotate.d" "$pkg/DEBIAN"
cp -a "$prefix/." "$pkg$prefix/"
rm -rf "$pkg$prefix/etc" "$pkg$prefix/var" "$pkg$prefix/php/man" "$pkg$prefix/include/php/ext/igbinary"
mkdir -p "$pkg$prefix/include/php/ext"
cp -a "$prefix/include/php/ext/igbinary" "$pkg$prefix/include/php/ext/" 2>/dev/null || true

cp php.ini-production "$pkg$etc/fpm/php.ini"
cp php.ini-production "$pkg$etc/cli/php.ini"
sed -i 's/^memory_limit = .*/memory_limit = -1/' "$pkg$etc/cli/php.ini"

opcache_so=$(find "$pkg$prefix/lib/php/extensions" -name opcache.so | head -1)
[ -n "$opcache_so" ] && printf '; priority=10\nzend_extension=opcache\n' > "$pkg$etc/mods-available/opcache.ini"
printf '; priority=20\nextension=igbinary\n' > "$pkg$etc/mods-available/igbinary.ini"
printf '; priority=25\nextension=redis\n' > "$pkg$etc/mods-available/redis.ini"
for sapi in cli fpm; do
  [ -n "$opcache_so" ] && ln -s ../../mods-available/opcache.ini "$pkg$etc/$sapi/conf.d/10-opcache.ini"
  ln -s ../../mods-available/igbinary.ini "$pkg$etc/$sapi/conf.d/20-igbinary.ini"
  ln -s ../../mods-available/redis.ini "$pkg$etc/$sapi/conf.d/25-redis.ini"
done

render() { sed -e "s|@LINE@|${line}|g" -e "s|@PRIO@|${line//./}|g" -e "s|@VERSION@|${version}|g" "$1" > "$2"; }
render "$root/build/files/php-fpm.conf.in" "$pkg$etc/fpm/php-fpm.conf"
render "$root/build/files/www.conf.in" "$pkg$etc/fpm/pool.d/www.conf"
render "$root/build/files/php-fpm.service.in" "$pkg/lib/systemd/system/php${line}-fpm.service"
render "$root/build/files/logrotate.in" "$pkg/etc/logrotate.d/php${line}-fpm"
for script in postinst prerm postrm; do
  render "$root/build/files/${script}.in" "$pkg/DEBIAN/${script}"
  chmod 755 "$pkg/DEBIAN/${script}"
done

ln -s "$prefix/bin/php" "$pkg/usr/bin/php${line}"
ln -s "$prefix/bin/phpize" "$pkg/usr/bin/phpize${line}"
ln -s "$prefix/bin/php-config" "$pkg/usr/bin/php-config${line}"
ln -s "$prefix/sbin/php-fpm" "$pkg/usr/sbin/php-fpm${line}"

# Every file under /etc is a conffile: a later upgrade keeps what a person changed.
(cd "$pkg" && find etc -type f | sed 's|^|/|' | sort) > "$pkg/DEBIAN/conffiles"

# Which libraries the binaries need, read from the binaries themselves.
mkdir -p "$work/shlibs/debian"
printf 'Source: codingcab-php\nPackage: codingcab-php%s\nArchitecture: amd64\n' "$line" > "$work/shlibs/debian/control"
elfs=("$pkg$prefix/bin/php" "$pkg$prefix/sbin/php-fpm")
while IFS= read -r so; do elfs+=("$so"); done < <(find "$pkg$prefix/lib/php/extensions" -name '*.so')
depends=$(cd "$work/shlibs" && dpkg-shlibdeps -O "${elfs[@]}" | sed -n 's/^shlibs:Depends=//p')
[ -n "$depends" ] || { echo "dpkg-shlibdeps found no dependencies; something is wrong" >&2; exit 1; }
echo "depends: ${depends}"

extensions="bcmath calendar ctype curl dom exif ffi fileinfo ftp gd gettext iconv igbinary intl mbstring mysql mysqli opcache pcntl pdo phar posix readline redis shmop simplexml sockets sodium sqlite3 sysvmsg sysvsem sysvshm tokenizer xml xmlreader xmlwriter xsl zip bz2"
provides="php${line}, php${line}-cli, php${line}-fpm, php${line}-common"
for e in $extensions; do provides="${provides}, php${line}-${e}"; done

cat > "$pkg/DEBIAN/control" <<EOF
Package: codingcab-php${line}
Version: ${version}-${revision}
Architecture: amd64
Section: php
Priority: optional
Maintainer: CodingCab <noreply@github.com>
Installed-Size: $(du -sk --exclude=DEBIAN "$pkg" | cut -f1)
Depends: ${depends}, systemd, ca-certificates
Provides: ${provides}
Conflicts: php${line}-common, php${line}-cli, php${line}-fpm
Replaces: php${line}-common, php${line}-cli, php${line}-fpm
Homepage: https://github.com/CodingCabProduction/php-builds
Description: PHP ${version} built from the php.net source (CodingCab)
 PHP ${version} compiled from php.net's signed source tarball by the CodingCabProduction/php-builds
 workflow, installed under ${prefix} with Debian's file layout: /usr/bin/php${line},
 /usr/sbin/php-fpm${line}, ${etc}, the php${line}-fpm service.
 Extensions: ${extensions}.
EOF

dpkg-deb --root-owner-group -Zxz --build "$pkg" "$root/dist/${asset}" > /dev/null
(cd "$root/dist" && sha256sum "$asset" > SHA256SUMS)
echo "package: $(du -h "$root/dist/${asset}" | cut -f1) ${asset}"
cat "$root/dist/SHA256SUMS"

cat > "$root/dist/RELEASE.md" <<EOF
PHP ${version}, built $(date -u +%Y-%m-%d) by the [build workflow](https://github.com/${GITHUB_REPOSITORY:-CodingCabProduction/php-builds}/actions) from
[php-${version}.tar.xz](https://www.php.net/distributions/php-${version}.tar.xz) (sha256 \`${sha256}\`, as published by php.net),
signature by ${who} (\`${signer}\`).

Package \`${asset}\` for Ubuntu 24.04 amd64. Installs under \`${prefix}\` with Debian's layout
(\`/usr/bin/php${line}\`, \`/usr/sbin/php-fpm${line}\`, \`${etc}\`, service \`php${line}-fpm\`).
Extensions: ${extensions}; igbinary ${igbinary_version}, redis ${redis_version}.

Install on a server:

    curl -fsSL -o ${asset} https://github.com/${GITHUB_REPOSITORY:-CodingCabProduction/php-builds}/releases/download/php-${version}/${asset}
    echo "$(cut -d' ' -f1 "$root/dist/SHA256SUMS")  ${asset}" | sha256sum -c -
    sudo apt-get install -y ./${asset}
EOF
# The builder runs as root; whoever called it (the workflow's runner user) publishes from dist/.
[ -z "${SUDO_UID:-}" ] || chown -R "${SUDO_UID}:${SUDO_GID:-$SUDO_UID}" "$root/dist"
echo "== done"
