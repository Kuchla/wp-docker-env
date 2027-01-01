<?php
/**
 * Ajustes só do ambiente local. Fica fora de wp-content de propósito,
 * para nunca ir para o servidor junto com o site.
 *
 * O PHP carrega este arquivo antes do WordPress. O WordPress aceita
 * filtros registrados antes dele por meio de $wp_filter.
 */

// Dentro do container, "localhost" é o próprio PHP, não o Nginx. Sem isto
// o WordPress não consegue chamar a si mesmo (tarefas agendadas, por exemplo).
$GLOBALS['wp_filter']['http_api_curl'][10][] = array(
	'accepted_args' => 3,
	'function'      => function ( $handle, $args, $url ) {
		$host = (string) parse_url( $url, PHP_URL_HOST );
		if ( 'localhost' === $host || '.localhost' === substr( $host, -10 ) ) {
			$port = parse_url( $url, PHP_URL_PORT );
			$port = $port ? $port : 80;
			curl_setopt( $handle, CURLOPT_CONNECT_TO, array( "$host:$port:nginx:80" ) );
		}
	},
);

// O 6.8 mudou o formato da senha ($wp$...). Isto ensina as versões anteriores
// a conferir esse formato, como o próprio WordPress faz a partir do 6.8. Assim
// todos entram com a mesma senha depois de um downgrade, sem mudar o banco.
$GLOBALS['wp_filter']['check_password'][1][] = array(
	'accepted_args' => 3,
	'function'      => function ( $check, $password, $hash ) {
		// Esta função existe a partir do 6.8, que não precisa de ajuda.
		if ( $check || function_exists( 'wp_password_needs_rehash' ) ) {
			return $check;
		}
		if ( 0 !== strpos( (string) $hash, '$wp$' ) || strlen( $password ) > 4096 ) {
			return $check;
		}
		$prepared = base64_encode( hash_hmac( 'sha384', $password, 'wp-sha384', true ) );
		return password_verify( $prepared, substr( $hash, 3 ) );
	},
);
