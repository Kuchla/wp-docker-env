#!/bin/sh
# Liga o Xdebug só quando ENABLE_XDEBUG=true no .env.
set -e

case "${ENABLE_XDEBUG:-false}" in
    true|TRUE|1|yes|on) export XDEBUG_MODE=debug,develop ;;
    *) export XDEBUG_MODE=off ;;
esac

exec docker-php-entrypoint "$@"
