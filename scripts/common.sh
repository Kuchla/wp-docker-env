#!/bin/bash
# Funções usadas por todos os comandos. Carregado por ./site.
# shellcheck disable=SC2034

log() { printf '%s\n' "$*"; }
die() { printf 'Erro: %s\n' "$*" >&2; exit 1; }

[ -f .env ] || die "este site ainda não foi instalado. Rode: ./site install"

set -a
# shellcheck disable=SC1091
source .env
set +a

wp() {
    docker compose --progress quiet run --rm wpcli wp "$@"
}

# Sem carregar temas e plugins: funciona mesmo quando um deles está quebrado.
wp_safe() { wp --skip-themes --skip-plugins "$@"; }

is_true() {
    case "${1,,}" in
        true|1|yes|y|on) return 0 ;;
        *) return 1 ;;
    esac
}

confirm() {
    local answer
    read -r -p "$1 [s/N] " answer || answer=""
    case "${answer,,}" in
        s|sim|y|yes) return 0 ;;
        *) return 1 ;;
    esac
}

url_scheme() { printf '%s' "${1%%://*}"; }

url_host() {
    local host="${1#*://}"
    host="${host%%/*}"
    printf '%s' "${host%%:*}"
}

# Grava uma variável no .env e também na execução atual.
set_env() {
    local key="$1" value="$2"

    if grep -q "^${key}=" .env; then
        sed -i "s|^${key}=.*|${key}=${value}|" .env
    else
        printf '%s=%s\n' "${key}" "${value}" >> .env
    fi

    export "${key}=${value}"
}

show_urls() {
    log ""
    log "Site:   ${WP_URL}"
    log "Painel: ${WP_URL%/}/wp-admin/"
}

# Desliga outro site feito com esta estrutura que use as mesmas portas.
# Se a porta for de outro programa, para e explica o que fazer.
free_ports() {
    local current port row name project label

    docker compose config -q || die "há um erro no compose.yaml ou no .env (veja a mensagem acima)."
    current="$(docker compose config | sed -n 's/^name: //p')"

    for port in "${HTTP_PORT:-80}" "${DB_PORT:-3306}"; do
        row="$(docker ps --filter "publish=${port}" \
            --format '{{.Names}}|{{.Label "com.docker.compose.project"}}|{{.Label "dev.wp-docker-env"}}' \
            | head -n 1)"

        if [ -n "${row}" ]; then
            IFS='|' read -r name project label <<< "${row}"

            if [ "${project}" = "${current}" ]; then
                continue
            elif [ "${label}" = "site" ]; then
                log "Desligando o site '${project}' (o conteúdo dele é mantido)..."
                docker compose -p "${project}" down
            elif [[ "${name}" == ddev-* ]]; then
                die "a porta ${port} está em uso pelo DDEV. Rode: ddev poweroff"
            else
                die "a porta ${port} está em uso pelo container '${name}'. Para desligar: docker stop ${name}"
            fi
        elif (exec 3<>"/dev/tcp/127.0.0.1/${port}") 2>/dev/null; then
            die "a porta ${port} está em uso por outro programa neste computador."
        fi
    done
}

ensure_wpcli_image() {
    local image="wordpress:cli-php$1"
    docker image inspect "${image}" >/dev/null 2>&1 || docker pull "${image}"
}

# Nome da imagem PHP, igual em todos os sites com a mesma versão do PHP, os
# mesmos arquivos e o mesmo usuário. Se algo disso muda, o nome muda junto, e
# um site com pacote antigo não usa nem sobrescreve a imagem de outro.
php_image_name() {
    local hash
    hash="$({
        cat docker/php/Dockerfile docker/php/entrypoint.sh
        echo "${USER_ID:-1000}:${GROUP_ID:-1000}"
    } | sha256sum | cut -c1-12)"
    printf 'wp-docker-env-php:%s-%s' "$1" "${hash}"
}

# Monta a imagem só se nenhum site montou uma igual antes.
ensure_php_image() {
    local image
    image="$(php_image_name "$1")"
    docker image inspect "${image}" >/dev/null 2>&1 && return 0
    log "Montando a imagem do PHP $1. Demora alguns minutos, só na primeira vez..."
    PHP_VERSION="$1" PHP_IMAGE="${image}" docker compose build --pull php
}

# Liga os containers e espera ficarem prontos.
containers_up() {
    if ! docker compose up -d --wait --wait-timeout 180 "$@"; then
        docker compose ps --all
        docker compose logs --tail=15
        die "os containers não ficaram prontos. O motivo deve estar nas mensagens acima."
    fi
}

# Espera a página inicial responder. O cookie evita que o Xdebug, se estiver
# ligado, pare esta visita em um breakpoint.
check_site() {
    local status="" i

    [ -f wordpress/wp-config.php ] || return 0

    for i in 1 2 3 4 5; do
        status="$(docker compose exec -T php \
            curl -s -o /dev/null -m 30 -w '%{http_code}' \
            -b XDEBUG_IGNORE=1 -H "Host: ${WP_URL#*://}" http://nginx/ \
            < /dev/null || true)"
        case "${status}" in
            000|502|503|504|"") sleep 1 ;;
            *) break ;;
        esac
    done

    case "${status}" in
        000|502|503|504|"")
            die "os containers estão ligados, mas o site não respondeu. Veja o motivo com: ./site logs" ;;
        5*)
            log ""
            log "ATENÇÃO: o site responde com erro (HTTP ${status})."
            log "O motivo está em wordpress/wp-content/debug.log"
            log "Se for o tema ou um plugin que exige um WordPress mais novo:"
            log "  ./site wp theme install twentytwentyone --activate --skip-themes"
            log "  ou ./site wp-version latest" ;;
    esac
}

start_environment() {
    # Criadas aqui para o Docker não as criar como root.
    mkdir -p \
        wordpress/wp-content/{themes,plugins,mu-plugins,uploads} \
        backups database

    free_ports
    ensure_wpcli_image "${PHP_VERSION}"
    ensure_php_image "${PHP_VERSION}"
    set_env PHP_IMAGE "$(php_image_name "${PHP_VERSION}")"
    containers_up
    configure_development
}

show_info() {
    docker compose ps
    log ""
    log "PHP:       $(docker compose exec -T php php -r 'echo PHP_VERSION;' < /dev/null)"
    log "MariaDB:   $(db_query 'SELECT VERSION()')"
    log "WordPress: $(wp_safe core version)"
    log "Tema:      $(wp_safe theme list --status=active --field=name)"
    log "Xdebug:    ${ENABLE_XDEBUG:-false}"

    if is_multisite; then
        log "Multisite: ligado"
        wp_safe site list --fields=blog_id,url
    else
        log "Multisite: desligado"
    fi
}

# Recria só o container do PHP. Com o site desligado, vale no próximo start.
apply_php_change() {
    if [ -z "$(docker compose ps -q nginx)" ]; then
        log "O site está desligado. A mudança vale quando você ligar: ./site start"
        return 0
    fi
    containers_up php
    check_site
}

change_xdebug() {
    case "$1" in
        on)  set_env ENABLE_XDEBUG true ;;
        off) set_env ENABLE_XDEBUG false ;;
        *)   die "uso: ./site xdebug on   ou   ./site xdebug off" ;;
    esac

    apply_php_change
    log "Xdebug: $1"
}

change_php() {
    local version="$1"

    case "${version}" in
        7.4|8.[0-5]) ;;
        *) die "uso: ./site php 8.4   (aceita 7.4 e de 8.0 a 8.5)" ;;
    esac

    # O .env só muda depois que as imagens ficam prontas.
    if ! ensure_wpcli_image "${version}" || ! ensure_php_image "${version}"; then
        die "não foi possível preparar o PHP ${version}. O site continua com o PHP ${PHP_VERSION}."
    fi

    set_env PHP_VERSION "${version}"
    set_env PHP_IMAGE "$(php_image_name "${version}")"
    apply_php_change
    log "Pronto: PHP ${version}"
}
