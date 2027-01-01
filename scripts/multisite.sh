#!/bin/bash
# Multisite: ligar, desligar, criar e copiar subsites. Carregado por ./site.

is_multisite() {
    grep -Eq "define\(\s*['\"]MULTISITE['\"]\s*,\s*true" wordpress/wp-config.php 2>/dev/null
}

require_multisite() {
    is_multisite || die "o Multisite está desligado. Para ligar: ./site multisite on"
}

table_prefix() { wp_safe config get table_prefix; }

# write_multisite_config <host> <subdomínios: true|false>
write_multisite_config() {
    wp_safe config set DOMAIN_CURRENT_SITE "$1"
    wp_safe config set PATH_CURRENT_SITE /
    wp_safe config set SITE_ID_CURRENT_SITE 1 --raw
    wp_safe config set BLOG_ID_CURRENT_SITE 1 --raw
    wp_safe config set WP_ALLOW_MULTISITE true --raw
    wp_safe config set SUBDOMAIN_INSTALL "$2" --raw
    wp_safe config set COOKIE_DOMAIN false --raw
    wp_safe config set MULTISITE true --raw
    set_env MULTISITE_SUBDOMAINS "$2"
    set_env ENABLE_MULTISITE true
}

remove_multisite_config() {
    local constant

    # MULTISITE sai primeiro e sem esconder erro: é ela que muda o modo do site.
    if is_multisite; then
        wp_safe config delete MULTISITE
    fi

    for constant in SUBDOMAIN_INSTALL DOMAIN_CURRENT_SITE PATH_CURRENT_SITE \
        SITE_ID_CURRENT_SITE BLOG_ID_CURRENT_SITE COOKIE_DOMAIN
    do
        wp_safe config delete "${constant}" >/dev/null 2>&1 || true
    done

    set_env ENABLE_MULTISITE false
}

# Atualiza as tabelas para a versão atual do WordPress, subsites incluídos.
update_wordpress_tables() {
    if is_multisite; then
        wp_safe core update-db --network
    else
        wp_safe core update-db
    fi
}

multisite_on() {
    local host prefix network_domain="" subdomains="${MULTISITE_SUBDOMAINS:-false}"
    local convert=(wp core multisite-convert "--title=${WP_TITLE}")

    if is_multisite; then
        set_env ENABLE_MULTISITE true
        log "O Multisite já está ligado."
        return 0
    fi

    host="$(url_host "${WP_URL}")"
    prefix="$(table_prefix)"

    # Se este site já foi Multisite, a rede e os subsites continuam no banco.
    if [ -n "$(db_query "SHOW TABLES LIKE '${prefix}sitemeta'")" ]; then
        network_domain="$(db_query "SELECT domain FROM ${prefix}site WHERE id = 1")"
    fi

    if [ -n "${network_domain}" ] && [ "${network_domain}" != "${host}" ]; then
        die "a rede guardada no banco usa '${network_domain}', mas o WP_URL do .env usa '${host}'. Volte o WP_URL e tente de novo."
    fi

    backup_database before-enable-multisite || die "o backup falhou. Nada foi alterado."
    prune_auto_backups

    if [ -n "${network_domain}" ]; then
        log "Religando a rede com os subsites que já existiam..."
        # Vale o tipo com que a rede foi criada, não o que está no .env.
        subdomains=false
        [ "$(db_query "SELECT meta_value FROM ${prefix}sitemeta
            WHERE site_id = 1 AND meta_key = 'subdomain_install' LIMIT 1")" = 1 ] && subdomains=true
    else
        log "Convertendo para Multisite..."
        # O conversor grava esta constante de novo; duplicada, geraria um aviso.
        wp_safe config delete WP_ALLOW_MULTISITE >/dev/null 2>&1 || true
        is_true "${subdomains}" && convert+=(--subdomains)
        "${convert[@]}"
    fi

    is_true "${subdomains}" && subdomains=true || subdomains=false
    write_multisite_config "${host}" "${subdomains}"

    # A versão do WordPress pode ter mudado enquanto era site único.
    if [ -n "${network_domain}" ]; then
        update_wordpress_tables
    fi

    log ""
    wp_safe site list --fields=blog_id,url
    log "Multisite ligado."
}

multisite_off() {
    if ! is_multisite; then
        set_env ENABLE_MULTISITE false
        log "O Multisite já está desligado."
        return 0
    fi

    backup_database before-disable-multisite || die "o backup falhou. Nada foi alterado."
    prune_auto_backups
    remove_multisite_config

    log ""
    log "Multisite desligado. O site principal continua igual."
    log "Os subsites não abrem agora, mas estão guardados: ./site multisite on traz de volta."
}

# Número do subsite com este nome; vazio se não existir.
subsite_id() {
    local where="path = '/$1/'"
    is_true "${MULTISITE_SUBDOMAINS:-false}" && where="domain = '$1.$(url_host "${WP_URL}")'"
    db_query "SELECT blog_id FROM ${PREFIX}blogs WHERE ${where} LIMIT 1"
}

subsite_url() {
    if is_true "${MULTISITE_SUBDOMAINS:-false}"; then
        printf '%s://%s.%s' "$(url_scheme "${WP_URL}")" "$1" "$(url_host "${WP_URL}")"
    else
        printf '%s/%s' "${WP_URL%/}" "$1"
    fi
}

# Para se o nome não servir ou já estiver em uso.
check_new_subsite() {
    [[ "$1" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] \
        || die "nome inválido: '$1'. Use letras minúsculas, números e hífen."
    [[ "$1" =~ ^(main|www|web|root|admin|page|comments|blog|files|feed|wp-.*)$ ]] \
        && die "o nome '$1' é reservado. Escolha outro."
    [ -z "$(subsite_id "$1")" ] || die "o subsite '$1' já existe. Nada foi alterado."

    if ! is_true "${MULTISITE_SUBDOMAINS:-false}" \
        && [ -n "$(db_query "SELECT ID FROM ${PREFIX}posts WHERE post_name = '$1'
            AND post_parent = 0 AND post_type = 'page' AND post_status <> 'trash' LIMIT 1")" ]
    then
        die "o site principal já tem uma página em /$1/, que deixaria de abrir. Escolha outro nome."
    fi
}

# O número de um subsite novo não pode repetir o de uma pasta de uploads ou de
# tabelas que já existem (por exemplo, depois de restaurar um backup antigo).
# Assim, imagens guardadas nunca se misturam com as de outro subsite.
reserve_subsite_number() {
    local last
    last="$({
        find wordpress/wp-content/uploads/sites -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null || true
        db_query "SELECT MAX(blog_id) FROM ${PREFIX}blogs"
        site_tables "${PREFIX}" false | grep -oE '^[0-9]+_' | tr -d _ || true
    } | grep -xE '[0-9]+' | sort -n | tail -n 1)"
    db_query "ALTER TABLE ${PREFIX}blogs AUTO_INCREMENT = $((last + 1))"
}

create_subsite() {
    [ -n "$1" ] || die 'uso: ./site new loja "Minha Loja"'
    require_multisite
    PREFIX="$(table_prefix)"
    check_new_subsite "$1"
    reserve_subsite_number

    wp site create --slug="$1" --title="${2:-$1}" --email="${WP_ADMIN_EMAIL}"
}

# Tabelas de um site. As do principal não têm número, então é preciso tirar
# da lista as globais e as dos subsites (wp_2_posts, wp_3_posts...).
site_tables() {
    local prefix="$1" is_main="$2" table name
    while read -r table; do
        name="${table#"${prefix}"}"
        if is_true "${is_main}"; then
            [[ "${name}" =~ ^[0-9]+_ ]] && continue
            case "${name}" in
                users|usermeta|blogs|blogmeta|blog_versions|site|sitemeta|sitecategories|signups|registration_log)
                    continue ;;
            esac
        fi
        printf '%s\n' "${name}"
    done < <(db_query "SELECT table_name FROM information_schema.tables
        WHERE table_schema = DATABASE() AND table_type = 'BASE TABLE'
        AND LEFT(table_name, CHAR_LENGTH('${prefix}')) = '${prefix}'")
}

# Desfaz uma cópia que parou no meio. Só mexe no subsite recém-criado.
rollback_copy() {
    [[ "${COPY_ID:-}" =~ ^[0-9]+$ ]] && [ "${COPY_ID}" -gt 1 ] || return 0
    local name prefix="${PREFIX}${COPY_ID}_"

    log "A cópia falhou. Removendo o subsite incompleto; a origem não foi alterada."
    for name in $(site_tables "${prefix}" false); do
        db_query "DROP TABLE \`${prefix}${name}\`"
    done
    db_query "DELETE FROM ${PREFIX}usermeta WHERE LEFT(meta_key, CHAR_LENGTH('${prefix}')) = '${prefix}';
        DELETE FROM ${PREFIX}blogmeta WHERE blog_id = ${COPY_ID};
        DELETE FROM ${PREFIX}blogs WHERE blog_id = ${COPY_ID}"
    rm -rf "wordpress/wp-content/uploads/sites/${COPY_ID:?}"
}

copy_site() {
    local from="$1" to="$2" title="$3"
    local from_id from_prefix to_prefix is_main=false to_url name host slugs
    local uploads=wordpress/wp-content/uploads from_uploads to_uploads
    local s='(\\?/)' # barra normal ou escapada, como em JSON

    [ -n "${from}" ] && [ -n "${to}" ] || die 'uso: ./site copy main loja ["Título"]   (main = site principal)'
    require_multisite
    PREFIX="$(table_prefix)"
    host="$(url_host "${WP_URL}")"

    if [ "${from}" = main ]; then
        from_id=1
        is_main=true
        from_prefix="${PREFIX}"
        from_uploads="${uploads}"
    else
        [[ "${from}" =~ ^[a-z0-9-]+$ ]] || die "nome inválido: '${from}'"
        from_id="$(subsite_id "${from}")"
        [ -n "${from_id}" ] || die "o subsite '${from}' não existe. Veja a lista: ./site info"
        from_prefix="${PREFIX}${from_id}_"
        from_uploads="${uploads}/sites/${from_id}"
    fi

    check_new_subsite "${to}"
    to_url="$(subsite_url "${to}")"

    backup_database before-copy || die "o backup falhou. Nada foi alterado."
    prune_auto_backups

    reserve_subsite_number

    log "Criando o subsite '${to}'..."
    COPY_ID=""
    trap rollback_copy EXIT
    COPY_ID="$(wp_safe site create --slug="${to}" --title="${title:-${to}}" --email="${WP_ADMIN_EMAIL}" --porcelain)"
    [[ "${COPY_ID}" =~ ^[0-9]+$ ]] || die "o WordPress não criou o subsite."
    to_prefix="${PREFIX}${COPY_ID}_"
    to_uploads="${uploads}/sites/${COPY_ID}"

    log "Copiando o banco..."
    {
        echo "SET SESSION sql_mode = 'NO_AUTO_VALUE_ON_ZERO';"
        for name in $(site_tables "${from_prefix}" "${is_main}"); do
            echo "DROP TABLE IF EXISTS \`${to_prefix}${name}\`;"
            echo "CREATE TABLE \`${to_prefix}${name}\` LIKE \`${from_prefix}${name}\`;"
            echo "INSERT INTO \`${to_prefix}${name}\` SELECT * FROM \`${from_prefix}${name}\`;"
        done

        # O prefixo também aparece no nome da opção com os papéis de usuário...
        echo "UPDATE ${to_prefix}options SET option_name = '${to_prefix}user_roles'
            WHERE option_name = '${from_prefix}user_roles';"
        echo "DELETE FROM ${to_prefix}options WHERE option_name = 'rewrite_rules'
            OR LEFT(option_name, 11) = '_transient_' OR LEFT(option_name, 16) = '_site_transient_';"

        # ...e nas permissões de cada usuário (wp_2_capabilities).
        echo "DELETE FROM ${PREFIX}usermeta
            WHERE LEFT(meta_key, CHAR_LENGTH('${to_prefix}')) = '${to_prefix}';"
        echo "INSERT INTO ${PREFIX}usermeta (user_id, meta_key, meta_value)
            SELECT user_id, CONCAT('${to_prefix}', SUBSTRING(meta_key, CHAR_LENGTH('${from_prefix}') + 1)), meta_value
            FROM ${PREFIX}usermeta
            WHERE LEFT(meta_key, CHAR_LENGTH('${from_prefix}')) = '${from_prefix}'
            AND SUBSTRING(meta_key, CHAR_LENGTH('${from_prefix}') + 1) NOT REGEXP '^[0-9]+_';"
        echo "UPDATE ${PREFIX}blogs new JOIN ${PREFIX}blogs old ON old.blog_id = ${from_id}
            SET new.public = old.public WHERE new.blog_id = ${COPY_ID};"
    } | db_load

    log "Copiando os uploads..."
    mkdir -p "${to_uploads}"
    if [ -d "${from_uploads}" ]; then
        # uploads/sites guarda os arquivos dos subsites: não faz parte do principal.
        tar -C "${from_uploads}" --exclude=./sites -cf - . | tar -C "${to_uploads}" -xf -
    fi

    log "Ajustando os endereços..."
    local replace=(wp_safe search-replace --regex --all-tables "--url=${to_url}" --report-changed-only)
    local tables="${to_prefix}*" host_re="${host//./\\.}"

    if is_true "${is_main}"; then
        "${replace[@]}" "wp-content${s}uploads(?!\\\\?/sites\\\\?/)(?![\\w-])" \
            "wp-content\${1}uploads\${1}sites\${1}${COPY_ID}" "${tables}"

        if is_true "${MULTISITE_SUBDOMAINS:-false}"; then
            "${replace[@]}" "${s}${s}${host_re}(?![\\w.:-])" "\${1}\${2}${to}.${host}" "${tables}"
        else
            # Links do principal para outros subsites continuam apontando para eles.
            slugs="$(db_query "SELECT TRIM(BOTH '/' FROM path) FROM ${PREFIX}blogs WHERE path <> '/'" | paste -sd '|')"
            "${replace[@]}" "${s}${s}${host_re}(?![\\w.:-])(?!\\\\?/(?:${slugs})(?![\\w-]))" \
                "\${1}\${2}${host}\${2}${to}" "${tables}"
        fi
    else
        "${replace[@]}" "uploads${s}sites${s}${from_id}(?!\\d)" \
            "uploads\${1}sites\${2}${COPY_ID}" "${tables}"

        if is_true "${MULTISITE_SUBDOMAINS:-false}"; then
            "${replace[@]}" "${s}${s}${from}\\.${host_re}(?![\\w.:-])" "\${1}\${2}${to}.${host}" "${tables}"
        else
            "${replace[@]}" "${s}${s}${host_re}${s}${from}(?![\\w-])" "\${1}\${2}${host}\${3}${to}" "${tables}"
        fi
    fi

    db_query "UPDATE ${to_prefix}options SET option_value = '${to_url}' WHERE option_name IN ('siteurl', 'home')"
    if [ -n "${title}" ]; then
        wp_safe option update blogname "${title}" --url="${to_url}"
    fi
    wp_safe cache flush >/dev/null 2>&1 || true

    trap - EXIT
    wp rewrite flush --url="${to_url}" >/dev/null 2>&1 || true

    log ""
    log "Pronto. '${from}' foi copiado para '${to}':"
    log "  ${to_url}/"
    log "  ${to_url}/wp-admin/"
}
