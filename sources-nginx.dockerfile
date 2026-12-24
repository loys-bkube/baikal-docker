# Builds Baikal from the sources in ./baikal (git submodule) instead of a release archive.
#
#   git submodule update --init
#   docker build -f sources-nginx.docker -t baikal:sources .

# Multi-stage build, see https://docs.docker.com/develop/develop-images/multistage-build/
FROM composer:2 AS builder

WORKDIR /build/baikal

# Same content as the "dist" target in baikal/Makefile
COPY baikal/composer.json baikal/LICENSE baikal/README.md ./
COPY baikal/Core Core
COPY baikal/html html

# Git on Windows checks out symlinks as text files containing the target path: restore them.
# Does nothing if the symlinks are already correct.
RUN find Core html -type f -size -2 | while read -r file; do \
    if [ "$(wc -l < "$file")" -eq 0 ] && grep -qE '^(\.\./)+[A-Za-z0-9_./-]+$' "$file"; then \
      ln -sfn "$(cat "$file")" "$file"; \
    fi; \
  done

# Install the PHP dependencies, then replace the symlinks with the files they point to.
# Baikal 0.13.1 requires twig ~3.31.1, which Composer blocks because of CVE-2026-156285 to
# CVE-2026-156288, fixed in 3.32.1. Remove the "composer require" line once Baikal has updated it.
RUN composer config platform.php 8.2 &&\
  composer require --no-update --no-interaction "twig/twig:~3.32.1" &&\
  composer install --no-interaction --no-dev --no-progress &&\
  rm composer.* &&\
  find . -type l -exec sh -ec 'target=$(readlink -f "$1"); test -e "$target"; rm "$1"; cp -rL "$target" "$1"' _ {} \; &&\
  test -z "$(find . -type l)" &&\
  rm -r vendor/twbs/bootstrap vendor/fortawesome/font-awesome &&\
  mkdir -p Specific/db config

# Final Docker image
FROM nginx:1.31.11

# Install dependencies: PHP (with libffi dependency) & SQLite3
RUN curl -o /etc/apt/trusted.gpg.d/php.gpg https://packages.sury.org/php/apt.gpg &&\
  apt update                  &&\
  apt install -y lsb-release  &&\
  echo "deb https://packages.sury.org/php/ $(lsb_release -sc) main" > /etc/apt/sources.list.d/php.list &&\
  apt remove -y lsb-release   &&\
  apt update                  &&\
    apt install -y            \
    php8.5-curl               \
    php8.5-fpm                \
    php8.5-mbstring           \
    php8.5-mysql              \
    php8.5-pgsql              \
    php8.5-sqlite3            \
    php8.5-xml                \
    sqlite3                   \
    msmtp msmtp-mta           &&\
  rm -rf /var/lib/apt/lists/* &&\
  sed -i 's/www-data/nginx/' /etc/php/8.5/fpm/pool.d/www.conf &&\
  sed -i 's/^listen = .*/listen = \/var\/run\/php-fpm.sock/' /etc/php/8.5/fpm/pool.d/www.conf &&\
  { \
    echo 'pm = dynamic'; \
    echo 'pm.max_children = 20'; \
    echo 'pm.start_servers = 4'; \
    echo 'pm.min_spare_servers = 2'; \
    echo 'pm.max_spare_servers = 6'; \
    echo 'pm.max_requests = 500'; \
    echo 'request_terminate_timeout = 60s'; \
    echo 'catch_workers_output = yes'; \
  } >> /etc/php/8.5/fpm/pool.d/www.conf

# Add Baikal & nginx configuration
COPY files/docker-entrypoint.d/*.sh files/docker-entrypoint.d/*.php files/docker-entrypoint.d/nginx/ /docker-entrypoint.d/
COPY --from=builder --chown=nginx:nginx /build/baikal /var/www/baikal
COPY files/nginx.conf /etc/nginx/conf.d/default.conf

VOLUME /var/www/baikal/config
VOLUME /var/www/baikal/Specific
