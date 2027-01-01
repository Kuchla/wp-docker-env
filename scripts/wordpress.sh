#!/bin/bash
# Instalação, versão do WordPress e reset. Carregado por ./site.

# Ajustes de desenvolvimento no wp-config.php. Roda uma vez por site: depois
# disso, o que você mudar à mão no wp-config.php é respeitado.
configure_development() {
    [ -f wordpress/wp-config.php ] || return 0
    grep -q "WP_ENVIRONMENT_TYPE" wordpress/wp-config.php && return 0

    log "Configurando o WordPress para desenvolvimento..."

    # A versão só muda quando você pedir.
    wp_safe config set WP_AUTO_UPDATE_CORE false --raw

    # Erros vão para wordpress/wp-content/debug.log, não para a tela.
    wp_safe config set WP_DEBUG true --raw
    wp_safe config set WP_DEBUG_LOG true --raw
    wp_safe config set WP_DEBUG_DISPLAY false --raw

    # Por último: a presença desta constante indica que tudo foi aplicado.
    wp_safe config set WP_ENVIRONMENT_TYPE local
}

# Lista do que vai para o Git em plugins/ e themes/. Fica dentro de cada pasta e
# não vem no pacote, para uma atualização nunca apagar o que você escreveu nela.
create_git_lists() {
    local folder example file

    for folder in plugins themes; do
        file="wordpress/wp-content/${folder}/.gitignore"
        [ -e "${file}" ] && continue

        example="meu-plugin"
        [ "${folder}" = themes ] && example="meu-tema"

        {
            echo "# Só vai para o Git o que estiver na lista abaixo."
            echo "/*"
            echo "!/.gitignore"
            echo ""
            echo "# Os feitos por você, um por linha, com ! e / no começo e sem # na frente."
            echo "# Exemplo de pasta:"
            echo "# !/${example}/"
            if [ "${folder}" = plugins ]; then
                echo "# Exemplo de plugin de um arquivo só:"
                echo "# !/${example}.php"
            fi
        } > "${file}"
    done
}

# Scripts de versões anteriores deste pacote, trocados pelo comando ./site.
remove_old_scripts() {
    local name
    for name in backup-db change-php create-site disable-multisite doctor \
        enable-multisite import-database lib/common logs reset restore-db setup \
        shell-db shell-php start status stop update-wordpress wp xdebug
    do
        rm -f "scripts/${name}.sh"
    done
    rmdir scripts/lib 2>/dev/null || true
}

install_site() {
    local theme

    remove_old_scripts

    log "Criando estrutura e ligando os containers..."
    start_environment
    create_git_lists
    wait_database

    if [ ! -f wordpress/wp-load.php ]; then
        log "Baixando WordPress ${WORDPRESS_VERSION}..."
        wp core download \
            --version="${WORDPRESS_VERSION}" \
            --locale="${WP_LOCALE:-pt_BR}" \
            --skip-content
    fi

    if [ ! -f wordpress/wp-config.php ]; then
        log "Criando wp-config.php..."
        wp config create \
            --dbname="${MYSQL_DATABASE}" \
            --dbuser="${MYSQL_USER}" \
            --dbpass="${MYSQL_PASSWORD}" \
            --dbhost=mariadb \
            --skip-check
        wp config set WP_ALLOW_MULTISITE true --raw
        wp config set FS_METHOD direct
    fi

    configure_development

    if ! wp_safe core is-installed --url="${WP_URL}" >/dev/null 2>&1; then
        log "Instalando WordPress..."
        wp core install \
            --url="${WP_URL}" \
            --title="${WP_TITLE}" \
            --admin_user="${WP_ADMIN_USER}" \
            --admin_password="${WP_ADMIN_PASSWORD}" \
            --admin_email="${WP_ADMIN_EMAIL}" \
            --locale="${WP_LOCALE:-pt_BR}" \
            --skip-email
    fi

    # O core vem sem temas; sem nenhum, o site abriria em branco.
    if [ -z "$(find wordpress/wp-content/themes -mindepth 2 -maxdepth 2 -name style.css -print -quit)" ]; then
        theme="$(wp_safe eval 'echo WP_DEFAULT_THEME;')"
        log "Instalando o tema padrão (${theme})..."
        wp theme install "${theme}" --activate --url="${WP_URL}"
    fi

    if [ -n "${WP_DEFAULT_THEME:-}" ]; then
        if wp_safe theme is-installed "${WP_DEFAULT_THEME}"; then
            wp theme activate "${WP_DEFAULT_THEME}" --url="${WP_URL}"
        else
            log "Aviso: tema '${WP_DEFAULT_THEME}' não encontrado."
        fi
    fi

    if is_true "${ENABLE_MULTISITE:-false}" && ! is_multisite; then
        multisite_on
    fi

    # Pacotes anteriores montavam uma imagem PHP por site.
    docker image rm "$(basename "${PWD}" | tr '[:upper:]' '[:lower:]')-php" >/dev/null 2>&1 || true

    check_site

    log ""
    log "Ambiente pronto."
    show_urls
}

change_wordpress() {
    local target="$1" current final downgrade=false

    [[ "${target}" =~ ^(latest|[0-9]+\.[0-9]+[0-9A-Za-z.-]*)$ ]] \
        || die "uso: ./site wp-version 6.9   ou   ./site wp-version latest"

    current="$(wp_safe core version)"
    log "WordPress ${current} -> ${target}"

    if [ "${current}" = "${target}" ]; then
        log "Já está nesta versão."
        return 0
    fi

    backup_database "before-update-${current}-to-${target}" \
        || die "o backup falhou. O WordPress não foi alterado."
    prune_auto_backups

    # Troca só o core: temas, plugins e uploads não são alterados.
    if [ "${target}" = "latest" ]; then
        wp_safe core update --locale="${WP_LOCALE:-pt_BR}"
    else
        printf '%s\n%s\n' "${target}" "${current}" | sort -V -C && downgrade=true
        wp_safe core update --version="${target}" --locale="${WP_LOCALE:-pt_BR}" --force
    fi

    # Ao descer, o banco fica como está: o WordPress não reverte o formato dele.
    if ! is_true "${downgrade}"; then
        update_wordpress_tables
    fi

    wp_safe cache flush >/dev/null 2>&1 || true

    final="$(wp_safe core version)"
    set_env WORDPRESS_VERSION "${final}"

    log ""
    log "Pronto: WordPress ${final}"
    log "Para desfazer, nesta ordem (a troca de versão cria outro backup e apaga este):"
    log "  ./site restore ${BACKUP_FILE}"
    log "  ./site wp-version ${current}"

    check_site
}

reset_site() {
    log "ATENÇÃO: isto apaga o banco (posts, páginas, usuários e subsites) e o core."
    log "wordpress/wp-content é mantido."
    confirm "Continuar?" || { log "Cancelado."; return 0; }

    # Uma última cópia do banco antes de apagar.
    if docker compose up -d --wait mariadb && backup_database before-reset; then
        prune_auto_backups
    else
        confirm "Não foi possível salvar uma cópia do banco. Apagar mesmo assim?" \
            || { log "Cancelado."; return 0; }
    fi

    docker compose down -v
    find wordpress -mindepth 1 -maxdepth 1 ! -name wp-content -exec rm -rf {} +

    log "Pronto. Para instalar de novo: ./site install"
}
