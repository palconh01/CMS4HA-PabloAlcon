#!/bin/bash
set -e

source /vagrant/.env
export DEBIAN_FRONTEND=noninteractive

apt-get update -y
apt-get install -y nfs-kernel-server php-fpm php-mysql php-curl php-gd php-mbstring php-xml php-xmlrpc php-soap php-intl php-zip curl tar mariadb-client

# 1. Descargar WordPress solo si no existe (idempotente)
mkdir -p /var/www/wordpress
if [ ! -f /var/www/wordpress/wp-login.php ]; then
  curl -fsSL https://wordpress.org/latest.tar.gz -o /tmp/wordpress.tar.gz
  tar -xzf /tmp/wordpress.tar.gz -C /var/www/
  rm -f /tmp/wordpress.tar.gz
fi

# 2. Claves de seguridad de WordPress (se generan una sola vez)
SALTS_FILE=/root/wp-salts.php
if [ ! -f "$SALTS_FILE" ]; then
  : > "$SALTS_FILE"
  for k in AUTH_KEY SECURE_AUTH_KEY LOGGED_IN_KEY NONCE_KEY AUTH_SALT SECURE_AUTH_SALT LOGGED_IN_SALT NONCE_SALT; do
    v=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 64 || true)
    echo "define( '$k', '$v' );" >> "$SALTS_FILE"
  done
fi

# 3. Configurar wp-config.php preparado para HAProxy y balanceador inverso
cat << EOWP > /var/www/wordpress/wp-config.php
<?php
define( 'DB_NAME', '${DB_NAME}' );
define( 'DB_USER', '${DB_USER}' );
define( 'DB_PASSWORD', '${DB_PASS}' );
define( 'DB_HOST', '${IP_HAPROXY}:3306' );
define( 'DB_CHARSET', 'utf8mb4' );
define( 'DB_COLLATE', '' );

$(cat "$SALTS_FILE")

// Soporte detrás de balanceador de carga Nginx
if ( isset(\$_SERVER['HTTP_X_FORWARDED_PROTO']) && \$_SERVER['HTTP_X_FORWARDED_PROTO'] === 'https' ) {
    \$_SERVER['HTTPS'] = 'on';
}
if ( isset(\$_SERVER['HTTP_X_FORWARDED_HOST']) ) {
    \$_SERVER['HTTP_HOST'] = \$_SERVER['HTTP_X_FORWARDED_HOST'];
}

\$table_prefix = 'wp_';
define( 'WP_DEBUG', false );

if ( ! defined( 'ABSPATH' ) ) {
    define( 'ABSPATH', __DIR__ . '/' );
}
require_once ABSPATH . 'wp-settings.php';
EOWP

chown -R www-data:www-data /var/www/wordpress
chmod -R 755 /var/www/wordpress

# 4. Exportar por NFS únicamente a los dos servidores web con root_squash
cat << EONFS > /etc/exports
/var/www/wordpress ${IP_WEB1}(rw,sync,no_subtree_check,root_squash) ${IP_WEB2}(rw,sync,no_subtree_check,root_squash)
EONFS

exportfs -ra
systemctl restart nfs-kernel-server
systemctl enable nfs-kernel-server

# 5. Configurar PHP-FPM en socket TCP (puerto 9000) solo para los dos servidores web
PHP_VER=$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')
POOL_CONF="/etc/php/${PHP_VER}/fpm/pool.d/www.conf"

sed -i "s|^listen = .*|listen = ${IP_NFS}:9000|" "$POOL_CONF"
if grep -q "^;listen.allowed_clients" "$POOL_CONF"; then
  sed -i "s|^;listen.allowed_clients = .*|listen.allowed_clients = ${IP_WEB1},${IP_WEB2}|" "$POOL_CONF"
elif grep -q "^listen.allowed_clients" "$POOL_CONF"; then
  sed -i "s|^listen.allowed_clients = .*|listen.allowed_clients = ${IP_WEB1},${IP_WEB2}|" "$POOL_CONF"
else
  echo "listen.allowed_clients = ${IP_WEB1},${IP_WEB2}" >> "$POOL_CONF"
fi

# 6. Permitir subir imágenes grandes desde WordPress
cat << EOPHP > /etc/php/${PHP_VER}/fpm/conf.d/99-uploads.ini
upload_max_filesize = 64M
post_max_size = 64M
EOPHP

systemctl restart "php${PHP_VER}-fpm"
systemctl enable "php${PHP_VER}-fpm"
