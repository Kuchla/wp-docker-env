ARG PHP_VERSION=8.3

FROM php:${PHP_VERSION}-fpm

ARG USER_ID=1000
ARG GROUP_ID=1000

RUN if grep -q 'bullseye' /etc/os-release; then \
        printf '%s\n' \
            'deb [check-valid-until=no] http://snapshot.debian.org/archive/debian/20260831T000000Z/ bullseye main' \
            'deb [check-valid-until=no] http://snapshot.debian.org/archive/debian/20260831T000000Z/ bullseye-updates main' \
            'deb [check-valid-until=no] http://snapshot.debian.org/archive/debian-security/20260831T000000Z/ bullseye-security main' \
            > /etc/apt/sources.list \
        && rm -f /etc/apt/sources.list.d/debian.sources; \
    fi \
    && rm -rf /var/lib/apt/lists/* \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
        curl \
        libfreetype6-dev \
        libicu-dev \
        libjpeg62-turbo-dev \
        libmagickwand-dev \
        libpng-dev \
        libwebp-dev \
        libzip-dev \
    && docker-php-ext-configure gd \
        --with-freetype \
        --with-jpeg \
        --with-webp \
    && docker-php-ext-install -j"$(nproc)" \
        exif \
        gd \
        intl \
        mysqli \
        pdo_mysql \
        zip \
    && if ! php -m | grep -qi 'opcache'; then \
        docker-php-ext-install opcache; \
    fi \
    && case "$(php -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION;')" in \
        7.4) xdebug_version=3.1.6 ;; \
        8.[0-5]) xdebug_version=3.5.3 ;; \
        *) echo "Sem versao do Xdebug definida para este PHP."; exit 1 ;; \
    esac \
    && pecl install "xdebug-${xdebug_version}" imagick-3.8.1 \
    && docker-php-ext-enable xdebug imagick \
    && groupmod -o -g "${GROUP_ID}" www-data \
    && usermod -o -u "${USER_ID}" -g "${GROUP_ID}" www-data \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /var/www/html

COPY docker/php/entrypoint.sh /usr/local/bin/project-entrypoint
RUN chmod +x /usr/local/bin/project-entrypoint
ENTRYPOINT ["project-entrypoint"]
CMD ["php-fpm"]
