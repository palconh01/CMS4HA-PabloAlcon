#!/bin/bash
set -e

# Cargar variables de entorno
source /vagrant/.env

NODE_IP="$1"
NODE_NAME="$2"
IS_BOOTSTRAP="$3"

export DEBIAN_FRONTEND=noninteractive

# Impedir que apt arranque MariaDB durante la instalación.
# Si arrancase antes de tener la configuración de Galera, el paquete falla
# ("Job for mariadb.service failed") y el nodo queda a medio instalar.
printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
chmod +x /usr/sbin/policy-rc.d
trap 'rm -f /usr/sbin/policy-rc.d' EXIT

apt-get update -y
apt-get install -y mariadb-server galera-4 rsync lsof

rm -f /usr/sbin/policy-rc.d

# Configurar Galera y escuchar solo en la red interna
cat << EOG > /etc/mysql/mariadb.conf.d/60-galera.cnf
[mysqld]
binlog_format=ROW
default-storage-engine=innodb
innodb_autoinc_lock_mode=2
bind-address=${NODE_IP}

# Configuración del clúster Galera
wsrep_on=ON
wsrep_provider=/usr/lib/galera/libgalera_smm.so
wsrep_cluster_name="galera_wp_pablo"
wsrep_cluster_address="gcomm://${IP_DB1},${IP_DB2},${IP_DB3}"
wsrep_sst_method=rsync
wsrep_node_address="${NODE_IP}"
wsrep_node_name="${NODE_NAME}"
EOG

# Evitar conflicto con bind-address por defecto de Debian
sed -i 's/^bind-address/#bind-address/' /etc/mysql/mariadb.conf.d/50-server.cnf

# Espera hasta que el nodo está sincronizado con el clúster
wait_synced() {
  local state=""
  for i in $(seq 1 90); do
    state=$(mysql -u root -N -e "SHOW STATUS LIKE 'wsrep_local_state_comment'" 2>/dev/null | awk '{print $2}')
    if [ "$state" = "Synced" ]; then
      echo "Nodo ${NODE_NAME} sincronizado (Synced)."
      return 0
    fi
    sleep 2
  done
  echo "ERROR: el nodo ${NODE_NAME} no llegó a Synced (último estado: '${state}')." >&2
  journalctl -u mariadb --no-pager | tail -30 >&2 || true
  return 1
}

# Arrancar según sea el nodo inicial (bootstrap) o nodo secundario
if [ "$IS_BOOTSTRAP" = "true" ]; then
  if ! mysqladmin ping --silent 2>/dev/null; then
    systemctl stop mariadb || true
    galera_new_cluster
  fi
  wait_synced

  # Crear base de datos y usuarios (idempotente)
  # El usuario de WordPress SOLO puede conectarse desde la IP de HAProxy
  mysql -u root << EOSQL
ALTER USER 'root'@'localhost' IDENTIFIED VIA mysql_native_password USING PASSWORD('${DB_ROOT_PASS}') OR unix_socket;
CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS '${DB_USER}'@'${IP_HAPROXY}' IDENTIFIED BY '${DB_PASS}';
GRANT ALL PRIVILEGES ON \`${DB_NAME}\`.* TO '${DB_USER}'@'${IP_HAPROXY}';
CREATE USER IF NOT EXISTS '${HAPROXY_CHECK_USER}'@'${IP_HAPROXY}';
FLUSH PRIVILEGES;
EOSQL
else
  systemctl restart mariadb
  wait_synced
fi

systemctl enable mariadb
