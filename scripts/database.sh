#!/bin/bash
# Banco: consultas, backup, restauração e importação. Carregado por ./site.

db_client() {
    docker compose exec -T mariadb "$@"
}

db_query() {
    db_client mariadb --silent --skip-column-names \
        -u root -p"${MYSQL_ROOT_PASSWORD}" "${MYSQL_DATABASE}" \
        -e "$1" < /dev/null
}

# Executa o SQL recebido pela entrada.
db_load() {
    db_client mariadb -u root -p"${MYSQL_ROOT_PASSWORD}" "${MYSQL_DATABASE}"
}

wait_database() {
    local i
    for i in $(seq 90); do
        db_query 'SELECT 1' >/dev/null 2>&1 && return 0
        sleep 1
    done
    die "o MariaDB não respondeu em ${i}s."
}

# Copia o banco para um arquivo e confere se a cópia chegou ao fim.
dump_database() {
    db_client mariadb-dump --single-transaction \
        -u root -p"${MYSQL_ROOT_PASSWORD}" "${MYSQL_DATABASE}" \
        > "$1" < /dev/null \
        && tail -n 5 "$1" | grep -q 'Dump completed'
}

# Pasta temporária, apagada quando o comando termina.
make_work_dir() {
    [ -z "${WORK_DIR:-}" ] || return 0
    mkdir -p backups
    WORK_DIR="$(mktemp -d backups/.tmp-XXXXXX)"
    trap 'rm -rf "${WORK_DIR:?}"' EXIT
}

# Só o banco: backups/<nome>-AAAAMMDD-HHMMSS.sql
# Usado antes de comandos que não mexem nos uploads.
backup_database() {
    local file
    file="backups/$1-$(date +%Y%m%d-%H%M%S).sql"

    mkdir -p backups
    log "Salvando o banco em ${file}..."

    # O arquivo final só aparece se o backup terminar bem.
    if ! dump_database "${file}.tmp"; then
        rm -f "${file}.tmp"
        return 1
    fi

    mv "${file}.tmp" "${file}"
    BACKUP_FILE="${file}"
}

# Banco e uploads juntos: backups/<nome>-AAAAMMDD-HHMMSS.tar.gz
backup_full() {
    local file
    file="backups/$1-$(date +%Y%m%d-%H%M%S).tar.gz"

    make_work_dir
    mkdir -p wordpress/wp-content/uploads
    log "Salvando o banco e as imagens em ${file}..."

    if ! dump_database "${WORK_DIR}/database.sql" \
        || ! tar -czf "${WORK_DIR}/backup.tar.gz" \
            -C "${PWD}/${WORK_DIR}" database.sql \
            -C "${PWD}/wordpress/wp-content" uploads
    then
        return 1
    fi

    mv "${WORK_DIR}/backup.tar.gz" "${file}"
    rm -f "${WORK_DIR}/database.sql"
    BACKUP_FILE="${file}"
}

backup_site() {
    backup_full wordpress || die "o backup falhou e nenhum arquivo foi criado. O site está ligado? (./site start)"
    log "Pronto: ${BACKUP_FILE} ($(du -h "${BACKUP_FILE}" | cut -f1))"
}

# Abre um backup completo em ${WORK_DIR}/unpacked e confere as duas partes.
unpack_full_backup() {
    make_work_dir
    mkdir "${WORK_DIR}/unpacked"

    if ! tar -xzf "$1" -C "${WORK_DIR}/unpacked" \
        || ! tail -n 5 "${WORK_DIR}/unpacked/database.sql" | grep -q 'Dump completed' \
        || [ ! -d "${WORK_DIR}/unpacked/uploads" ]
    then
        die "o arquivo $1 está incompleto ou não foi feito por ./site backup. Nada foi alterado."
    fi
}

# Junta as imagens do backup às atuais. Nenhuma imagem atual é apagada.
restore_uploads() {
    mkdir -p wordpress/wp-content/uploads
    cp -a "${WORK_DIR}/unpacked/uploads/." wordpress/wp-content/uploads/
}

# Mantém só o último backup automático. Só apaga nomes gerados pelos comandos:
# os de "./site backup" e qualquer outro arquivo da pasta não são tocados.
prune_auto_backups() {
    local file
    local pattern='^backups/before-(update-.+|restore|import|copy|reset|reset-single|enable-multisite|disable-multisite)-[0-9]{8}-[0-9]{6}\.(sql|tar\.gz)$'

    [ -s "${BACKUP_FILE:-}" ] || return 0

    for file in backups/before-*; do
        if [[ "${file}" =~ ${pattern} ]] && [ -f "${file}" ] && [ "${file}" != "${BACKUP_FILE}" ]; then
            rm -f -- "${file}"
        fi
    done
}

restore_database() {
    local file="$1"
    [ -f "${file}" ] || die "uso: ./site restore backups/arquivo.tar.gz   (ou .sql)"

    wait_database

    case "${file}" in
        *.tar.gz)
            unpack_full_backup "${file}"
            # Inclui as imagens: uma de mesmo nome pode ser trocada pela do backup.
            backup_full before-restore || die "o backup do estado atual falhou. Nada foi restaurado."
            log "Restaurando o banco..."
            db_load < "${WORK_DIR}/unpacked/database.sql"
            log "Restaurando as imagens..."
            restore_uploads ;;
        *.sql)
            backup_database before-restore || die "o backup do banco atual falhou. Nada foi restaurado."
            log "Restaurando o banco (este arquivo não contém imagens)..."
            db_load < "${file}" ;;
        *) die "formato não aceito. Use .tar.gz ou .sql" ;;
    esac

    # Só agora: o arquivo restaurado pode ser um dos automáticos.
    prune_auto_backups
    wp_safe cache flush >/dev/null 2>&1 || true
    log "Pronto. O estado anterior ficou em ${BACKUP_FILE}"
}

# O prefixo certo é o da tabela *_options que também tem *_users. Só *_options
# não basta: numa rede, wp_2_options vem antes de wp_options.
detect_table_prefix() {
    local tables candidate
    tables="$(grep -oE 'CREATE TABLE (IF NOT EXISTS )?[`"]?[A-Za-z0-9_]+' "$1" | sed -E 's/.*[ `"]//' || true)"

    while read -r candidate; do
        candidate="${candidate%options}"
        if grep -qx "${candidate}users" <<< "${tables}"; then
            IMPORT_PREFIX="${candidate}"
            IMPORT_MULTISITE=false
            if grep -qx "${candidate}blogs" <<< "${tables}" && grep -qx "${candidate}sitemeta" <<< "${tables}"; then
                IMPORT_MULTISITE=true
            fi
            return 0
        fi
    done < <(grep 'options$' <<< "${tables}")

    die "não encontrei as tabelas do WordPress neste arquivo."
}

# Troca os domínios da rede direto no banco: o WordPress só abre depois disso.
import_network_urls() {
    local target_url="$1" host="$2" old_domain blog_id domain path table

    old_domain="$(db_query "SELECT domain FROM ${IMPORT_PREFIX}site WHERE id = 1")"
    [ -n "${old_domain}" ] || die "não encontrei o domínio da rede no banco importado."

    db_query "
        UPDATE ${IMPORT_PREFIX}site SET domain = '${host}', path = '/' WHERE id = 1;
        UPDATE ${IMPORT_PREFIX}blogs SET domain = REPLACE(domain, '${old_domain}', '${host}');
        UPDATE ${IMPORT_PREFIX}sitemeta SET meta_value = '${target_url}/' WHERE meta_key = 'siteurl' AND site_id = 1;"

    while IFS=$'\t' read -r blog_id domain path; do
        table="${IMPORT_PREFIX}${blog_id}_options"
        [ "${blog_id}" = 1 ] && table="${IMPORT_PREFIX}options"
        path="${path%/}"
        db_query "UPDATE ${table} SET option_value = '$(url_scheme "${target_url}")://${domain}${path}'
            WHERE option_name IN ('siteurl', 'home')"
    done < <(db_query "SELECT blog_id, domain, path FROM ${IMPORT_PREFIX}blogs ORDER BY blog_id")
}

import_database() {
    local file="$1" target_url="${WP_URL%/}" old_url old_host old_scheme host scheme subdomains with_uploads=false
    local replace=(wp_safe search-replace --all-tables-with-prefix --precise --skip-columns=guid --report-changed-only)

    [ -f "${file}" ] || die "uso: ./site import database/arquivo.sql   (ou .sql.gz, ou um .tar.gz de ./site backup)"
    [ -f wordpress/wp-config.php ] || die "instale o site antes: ./site install"

    host="$(url_host "${target_url}")"
    scheme="$(url_scheme "${target_url}")"

    make_work_dir
    IMPORT_FILE="${WORK_DIR}/import.sql"

    case "${file}" in
        *.tar.gz)
            unpack_full_backup "${file}"
            IMPORT_FILE="${WORK_DIR}/unpacked/database.sql"
            with_uploads=true ;;
        *.sql.gz) gzip -dc "${file}" > "${IMPORT_FILE}" ;;
        *.sql)    cp "${file}" "${IMPORT_FILE}" ;;
        *)        die "formato não aceito. Use .sql, .sql.gz ou .tar.gz" ;;
    esac

    detect_table_prefix "${IMPORT_FILE}"

    log "Arquivo:   ${file}"
    log "Prefixo:   ${IMPORT_PREFIX}"
    log "Multisite: ${IMPORT_MULTISITE}"
    log "O banco atual deste site será substituído."
    confirm "Continuar?" || { log "Cancelado."; return 0; }

    wait_database
    if is_true "${with_uploads}"; then
        backup_full before-import || die "o backup do estado atual falhou. Nada foi importado."
    else
        backup_database before-import || die "o backup do banco atual falhou. Nada foi importado."
    fi

    db_query "
        DROP DATABASE IF EXISTS \`${MYSQL_DATABASE}\`;
        CREATE DATABASE \`${MYSQL_DATABASE}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
        GRANT ALL PRIVILEGES ON \`${MYSQL_DATABASE}\`.* TO '${MYSQL_USER}'@'%';"

    log "Importando..."
    db_load < "${IMPORT_FILE}"
    if is_true "${with_uploads}"; then
        restore_uploads
    fi

    old_url="$(db_query "SELECT option_value FROM ${IMPORT_PREFIX}options WHERE option_name = 'siteurl' LIMIT 1")"
    old_url="${old_url%/}"
    [ -n "${old_url}" ] || die "não encontrei o endereço original no banco importado."
    old_host="$(url_host "${old_url}")"
    old_scheme="$(url_scheme "${old_url}")"

    log "Trocando ${old_url} por ${target_url}..."
    wp_safe config set table_prefix "${IMPORT_PREFIX}" --type=variable

    if is_true "${IMPORT_MULTISITE}"; then
        subdomains=false
        [ "$(db_query "SELECT COUNT(DISTINCT domain) FROM ${IMPORT_PREFIX}blogs")" -gt 1 ] && subdomains=true
        [ "$(db_query "SELECT COUNT(*) FROM ${IMPORT_PREFIX}blogs")" -le 1 ] && subdomains="${MULTISITE_SUBDOMAINS:-false}"
        import_network_urls "${target_url}" "${host}"
        write_multisite_config "${host}" "${subdomains}"
    else
        remove_multisite_config
        # Endereço completo primeiro, com porta e pasta (https://ex.com/blog).
        if [ "${old_url}" != "${target_url}" ]; then
            "${replace[@]}" "${old_url}" "${target_url}"
        fi
    fi

    if [ "${old_host}" != "${host}" ]; then
        "${replace[@]}" "${old_host}" "${host}"
    fi
    if [ "${old_scheme}" != "${scheme}" ]; then
        "${replace[@]}" "${old_scheme}://${host}" "${scheme}://${host}"
    fi

    prune_auto_backups
    wp cache flush >/dev/null 2>&1 || true
    wp rewrite flush --hard >/dev/null 2>&1 || true

    log ""
    log "Importação concluída."
    show_urls
}
