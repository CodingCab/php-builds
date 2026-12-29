# php-builds

PHP for our servers, built by us from php.net's signed source. No third-party package repository
is in the chain: the only inputs are php.net (the tarball, its checksum and its signature, checked
against the release managers' keys kept in `keys/`), Ubuntu 24.04's own libraries, and the two
PECL extensions' source from their GitHub tags.

## What is published

One GitHub release per PHP version, `php-X.Y.Z`, holding:

- `codingcab-phpX.Y_X.Y.Z-R_amd64.deb` — the package for Ubuntu 24.04 (R is the packaging
  revision from `versions.json`).
- `SHA256SUMS` — its checksum.
- `build.log` — everything the build printed, signature check included.

And one release per line, `php-X.Y`, holding `LATEST`: three lines naming the newest published
build of that line (`version=`, `asset=`, `sha256=`). A server reads that file first, then
downloads the package from the release it names.

## What the package installs

PHP under `/opt/php-X.Y`, laid out like Debian's packages so nothing else has to change:

| Debian's name | This package |
|---|---|
| `/usr/bin/phpX.Y`, `/usr/sbin/php-fpmX.Y` | symlinks into `/opt/php-X.Y` |
| `php` | `update-alternatives`, priority 83 / 84 |
| `/etc/php/X.Y/cli/php.ini`, `/etc/php/X.Y/fpm/php.ini` | php.ini-production (cli: memory_limit -1) |
| `/etc/php/X.Y/fpm/php-fpm.conf`, `pool.d/www.conf` | pool on `/run/php/phpX.Y-fpm.sock` |
| `/etc/php/X.Y/mods-available`, `conf.d` links | opcache, igbinary, redis |
| `phpX.Y-fpm.service` | Type=notify, the same hardening as Debian's unit |

Extensions: bcmath bz2 calendar ctype curl dom exif ffi fileinfo ftp gd (jpeg, webp, freetype)
gettext iconv igbinary intl mbstring mysqli mysqlnd opcache openssl pcntl pdo_mysql
pdo_sqlite phar posix readline redis session shmop simplexml sockets sodium sqlite3 sysvmsg sysvsem
sysvshm tokenizer xml xmlreader xmlwriter xsl zip zlib, argon2id passwords.

The package `Provides` and `Conflicts` with the Debian/PPA `phpX.Y-*` names, so it replaces them
and anything that asks for `php8.3-fpm` is satisfied.

## Install on a server

```bash
L=8.3
curl -fsSL -o LATEST "https://github.com/CodingCabProduction/php-builds/releases/download/php-$L/LATEST"
V=$(sed -n 's/^version=//p' LATEST); A=$(sed -n 's/^asset=//p' LATEST); S=$(sed -n 's/^sha256=//p' LATEST)
curl -fsSL -o "$A" "https://github.com/CodingCabProduction/php-builds/releases/download/php-$V/$A"
echo "$S  $A" | sha256sum -c -
sudo apt-get install -y "./$A"
```

Laravel Deployer does exactly this when it installs or updates PHP on a managed server.

## How a build happens

`.github/workflows/build.yml` runs every day at 04:17 UTC, on every push to `main`, and by hand
(with a line and a "force" switch). `build/plan.sh` asks php.net for the newest version of each
line in `versions.json` and skips what is already published. `build/build.sh` downloads, checks
the sha256 and the signature, compiles, builds the two PECL extensions, lays the tree out and
makes the `.deb` (dependencies read from the binaries with `dpkg-shlibdeps`). `build/check.sh`
installs the package in a clean `ubuntu:24.04` container and proves the version, every extension,
both ini files and an FPM request. `build/publish.sh` creates the release and moves `LATEST`.

A published version never changes. To rebuild the same PHP version with a packaging change, raise
`revision` in `versions.json`: the next run publishes `…-2_amd64.deb` next to `…-1` and `LATEST`
moves to it.

`extensions` in `versions.json` pins the igbinary and redis tag every line is built with;
`extensions_by_line["X.Y"]` overrides a pin for one line that needs a newer tag or commit (8.5 and
8.6 need an igbinary newer than any release). From PHP 8.5 opcache is part of the binary, so those
packages carry no `opcache.ini`; `php -m` still lists Zend OPcache.

## Keys

`keys/*.asc` are the release managers' public keys; `keys/ALLOWED` says which fingerprint may sign
which line (from <https://www.php.net/gpg-keys.php>). When php.net names a new release manager,
add the key file and the line. A tarball signed by any other key fails the build.
