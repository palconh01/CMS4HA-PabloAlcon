# Despliegue de WordPress en alta disponibilidad (4 capas) con LEMP, Vagrant y MariaDB Galera

**Autor:** Pablo Alcón Hernández
**Módulo:** Administración de Sistemas Informáticos en Red (ASIR)
**Enlace al screencast:** `[PEGAR AQUÍ EL ENLACE AL VÍDEO]`

---

## Índice

1. [Introducción y arquitectura](#1-introducción-y-arquitectura)
   - [Descripción del proyecto](#11-descripción-del-proyecto)
   - [Requisitos](#12-requisitos)
   - [Estructura del repositorio](#13-estructura-del-repositorio)
   - [Esquema de la infraestructura](#14-esquema-de-la-infraestructura)
   - [Direccionamiento IP y recursos](#15-direccionamiento-ip-y-recursos)
   - [Puesta en marcha](#16-puesta-en-marcha)
2. [Explicación paso a paso de las instalaciones y configuraciones](#2-explicación-paso-a-paso-de-las-instalaciones-y-configuraciones)
   - [Variables de entorno y Vagrantfile](#21-variables-de-entorno-y-vagrantfile)
   - [Capa 4: clúster MariaDB Galera](#22-capa-4-clúster-mariadb-galera)
   - [Capa 3: balanceador de base de datos HAProxy](#23-capa-3-balanceador-de-base-de-datos-haproxy)
   - [Capa 2: servidor NFS y PHP-FPM](#24-capa-2-servidor-nfs-y-php-fpm)
   - [Capa 2: servidores web Nginx](#25-capa-2-servidores-web-nginx)
   - [Capa 1: balanceador de carga Nginx](#26-capa-1-balanceador-de-carga-nginx)
   - [Instalación y personalización de WordPress](#27-instalación-y-personalización-de-wordpress)
   - [Pruebas de alta disponibilidad](#28-pruebas-de-alta-disponibilidad)
3. [Cómo volver a arrancar el clúster Galera tras apagar todas las máquinas](#3-cómo-volver-a-arrancar-el-clúster-galera-tras-apagar-todas-las-máquinas)
4. [Problemas encontrados y cómo se resolvieron](#4-problemas-encontrados-y-cómo-se-resolvieron)
5. [Bibliografía y uso de herramientas de IA](#5-bibliografía-y-uso-de-herramientas-de-ia)

---

## 1. Introducción y arquitectura

### 1.1. Descripción del proyecto

Este proyecto implementa el despliegue automatizado del CMS **WordPress** sobre una infraestructura en **alta disponibilidad de 4 capas**, basada en una pila **LEMP** (Linux, Nginx, MariaDB y PHP-FPM). Todo el entorno se levanta en local con **Vagrant** (caja `debian/bookworm64`) y **VirtualBox**, y se aprovisiona con scripts de **Bash** que son idempotentes (se pueden volver a ejecutar sin duplicar configuración) y que leen sus parámetros de un fichero `.env`.

Las capas son las siguientes:

1. **Capa 1 (frontend):** un balanceador de carga Nginx, que es la única máquina accesible desde el equipo anfitrión, a través del puerto mapeado `8080`.
2. **Capa 2 (backend):** dos servidores web Nginx y una máquina con el servidor NFS y el motor PHP-FPM.
3. **Capa 3:** un balanceador de base de datos HAProxy.
4. **Capa 4 (datos):** un clúster MariaDB Galera de tres nodos.

Las capas 2, 3 y 4 están en una red interna de VirtualBox (`red_interna_pablo`) a la que no llega el equipo anfitrión. Los servidores web leen el código de WordPress por NFS y envían los `.php` al motor PHP-FPM por TCP. WordPress se conecta a la base de datos únicamente a través de HAProxy, que reparte las conexiones entre los tres nodos del clúster.

### 1.2. Requisitos

- VirtualBox y Vagrant instalados en el equipo anfitrión.
- Unos **6 GB de RAM libres**: tres nodos de 1 GB y cinco máquinas de 512 MB. Si el equipo va justo de memoria, se puede bajar la memoria de los nodos del clúster a 768 MB en el `Vagrantfile`.
- Conexión a internet (los scripts descargan paquetes de Debian y WordPress).
- El puerto `8080` del anfitrión libre.

### 1.3. Estructura del repositorio

```text
wordpress-ha-pablo/
├── .env.example          # Plantilla de variables, sin contraseñas reales
├── .gitignore            # Excluye .env y .vagrant/
├── .gitattributes        # Fuerza finales de línea LF en los scripts
├── README.md             # Este documento
├── Vagrantfile
├── img/                  # Capturas de pantalla de este documento
└── scripts/
    ├── galera.sh         # Nodos del clúster MariaDB Galera
    ├── haproxy.sh        # Balanceador de base de datos
    ├── servernfs.sh      # Servidor NFS + PHP-FPM + WordPress
    ├── serverweb.sh      # Servidores web Nginx (mismo script para los dos)
    └── balanceador.sh    # Balanceador de carga Nginx
```

El fichero `.env` no se sube al repositorio. Si no existe, el `Vagrantfile` lo genera automáticamente a partir de `.env.example` (véase el apartado 2.1).

### 1.4. Esquema de la infraestructura

```text
                    [ Máquina anfitriona ]
                              |
                    http://localhost:8080
                              |
+-------------------------------------------------------------------+
| CAPA 1: Frontend (expuesta por puerto mapeado 8080 -> 80)         |
|                [ balanceadorPablo - 192.168.50.10 ]               |
|                        (Nginx, balanceador)                       |
+---------------------------------+---------------------------------+
                                  |  Red interna: 192.168.50.0/24
                +-----------------+-----------------+
                |                                   |
+-------------------------------+   +-------------------------------+
| CAPA 2: Backend web           |   | CAPA 2: Backend web           |
| [ serverweb1Pablo - .50.11 ]  |   | [ serverweb2Pablo - .50.12 ]  |
|           (Nginx)             |   |           (Nginx)             |
+---------------+---------------+   +---------------+---------------+
                |    NFS (archivos) + TCP:9000      |
                +-----------------+-----------------+
                                  |
+---------------------------------+---------------------------------+
| CAPA 2: Backend de aplicación y almacenamiento                    |
|                [ serverNFSPablo - 192.168.50.13 ]                 |
|                  (servidor NFS + motor PHP-FPM)                   |
+---------------------------------+---------------------------------+
                                  |  SQL (TCP:3306)
+---------------------------------+---------------------------------+
| CAPA 3: Balanceador de base de datos                              |
|                [ proxyBBDDPablo - 192.168.50.20 ]                 |
|                            (HAProxy)                              |
+---------------------------------+---------------------------------+
                                  |
         +------------------------+------------------------+
         |                        |                        |
+-----------------+      +-----------------+      +-----------------+
| CAPA 4: Datos   |      | CAPA 4: Datos   |      | CAPA 4: Datos   |
| serverdatosPablo|<---->|serverdatos2Pablo|<---->|serverdatos3Pablo|
|  192.168.50.31  |      |  192.168.50.32  |      |  192.168.50.33  |
+-----------------+      +-----------------+      +-----------------+
                        (clúster MariaDB Galera)
```

### 1.5. Direccionamiento IP y recursos

| Capa | Hostname | Rol / servicios | IP red interna | RAM | Puerto expuesto |
| --- | --- | --- | --- | --- | --- |
| **Capa 1** | `balanceadorPablo` | Balanceador HTTP (Nginx) | `192.168.50.10` | 512 MB | `8080 -> 80` |
| **Capa 2** | `serverweb1Pablo` | Servidor web (Nginx + cliente NFS) | `192.168.50.11` | 512 MB | Ninguno |
| **Capa 2** | `serverweb2Pablo` | Servidor web (Nginx + cliente NFS) | `192.168.50.12` | 512 MB | Ninguno |
| **Capa 2** | `serverNFSPablo` | Servidor NFS + PHP-FPM (TCP 9000) | `192.168.50.13` | 512 MB | Ninguno |
| **Capa 3** | `proxyBBDDPablo` | Balanceador de BBDD (HAProxy) | `192.168.50.20` | 512 MB | Ninguno |
| **Capa 4** | `serverdatosPablo` | Nodo 1 MariaDB Galera (arranque del clúster) | `192.168.50.31` | 1024 MB | Ninguno |
| **Capa 4** | `serverdatos2Pablo` | Nodo 2 MariaDB Galera | `192.168.50.32` | 1024 MB | Ninguno |
| **Capa 4** | `serverdatos3Pablo` | Nodo 3 MariaDB Galera | `192.168.50.33` | 1024 MB | Ninguno |

### 1.6. Puesta en marcha

```bash
git clone <https://github.com/palconh01/CMS4HA-PabloAlcon>
cd wordpress-ha-pablo
vagrant up
```

No hace falta crear ningún fichero a mano. El proceso tarda varios minutos, porque se instalan paquetes en las ocho máquinas, que se crean en este orden: nodos Galera, HAProxy, NFS + PHP-FPM, servidores web y balanceador. Al terminar, WordPress es accesible desde el anfitrión en `http://localhost:8080`.

---

## 2. Explicación paso a paso de las instalaciones y configuraciones

### 2.1. Variables de entorno y Vagrantfile

Todas las direcciones IP, el nombre de la base de datos y las contraseñas se centralizan en el fichero `.env`, que se carga desde cada script con `source /vagrant/.env`. El repositorio incluye `.env.example`, una plantilla sin contraseñas reales:

```bash
# Red interna
NET_PREFIX=192.168.50
IP_BALANCER=192.168.50.10
IP_WEB1=192.168.50.11
IP_WEB2=192.168.50.12
IP_NFS=192.168.50.13
IP_HAPROXY=192.168.50.20
IP_DB1=192.168.50.31
IP_DB2=192.168.50.32
IP_DB3=192.168.50.33

# Base de datos
DB_NAME=wordpress_db
DB_USER=wp_user
DB_PASS=CAMBIAR_PASSWORD_WP
DB_ROOT_PASS=CAMBIAR_PASSWORD_ROOT
HAPROXY_CHECK_USER=haproxy_check

# WordPress
WP_PORT=8080
```

El fichero `.env` real está excluido mediante `.gitignore`. Para que la infraestructura arranque con un simple `vagrant up` tras clonar el repositorio, el `Vagrantfile` genera el `.env` de forma automática si no existe, sustituyendo las contraseñas de ejemplo por valores aleatorios:

```ruby
unless File.exist?(env_file)
  contenido = File.read(env_template).delete("\r")
  contenido = contenido.gsub("CAMBIAR_PASSWORD_WP")   { SecureRandom.hex(12) }
  contenido = contenido.gsub("CAMBIAR_PASSWORD_ROOT") { SecureRandom.hex(12) }
  File.binwrite(env_file, contenido)
end
```

Si se prefieren contraseñas propias, basta con crear antes un `.env` a partir de la plantilla.

El `Vagrantfile` define las ocho máquinas en un **orden de dependencias estricto**, porque Vagrant las crea en el orden en que se declaran:

1. Clúster MariaDB Galera: `serverdatosPablo` inicia el clúster y los nodos 2 y 3 se unen a él.
2. `proxyBBDDPablo`: HAProxy encuentra los tres nodos ya activos.
3. `serverNFSPablo`: descarga WordPress, configura `wp-config.php` hacia HAProxy y exporta la carpeta por NFS.
4. `serverweb1Pablo` y `serverweb2Pablo`: montan el recurso NFS, que ya está disponible.
5. `balanceadorPablo`: recibe el tráfico y lo reparte entre los dos servidores web. Es la única máquina con un puerto mapeado (`80` del invitado a `8080` del anfitrión).

Todas las máquinas comparten la red interna con `virtualbox__intnet: "red_interna_pablo"`, a la que el anfitrión no tiene acceso.

<details>
<summary>Ver el Vagrantfile completo</summary>

```ruby
# -*- mode: ruby -*-
# vi: set ft=ruby :

require 'securerandom'

# Si no existe .env (por ejemplo, tras clonar el repositorio), se genera a partir de
# .env.example sustituyendo las contraseñas de ejemplo por valores aleatorios.
# Así "vagrant up" funciona sin ningún paso manual y sin guardar contraseñas reales en Git.
env_file     = File.join(File.dirname(__FILE__), ".env")
env_template = File.join(File.dirname(__FILE__), ".env.example")
unless File.exist?(env_file)
  contenido = File.read(env_template).delete("\r")
  contenido = contenido.gsub("CAMBIAR_PASSWORD_WP")   { SecureRandom.hex(12) }
  contenido = contenido.gsub("CAMBIAR_PASSWORD_ROOT") { SecureRandom.hex(12) }
  File.binwrite(env_file, contenido)
end

Vagrant.configure("2") do |config|
  config.vm.box = "debian/bookworm64"
  config.vm.box_check_update = false
  config.vm.boot_timeout = 600

  # Red interna compartida (la anfitriona NO tiene acceso a esta red)
  INTNET = "red_interna_pablo"

  # 1. CAPA 4: Clúster MariaDB Galera (1 GB RAM por nodo)
  # Orden importante: el nodo 1 (bootstrap) debe levantarse antes que los nodos 2 y 3
  config.vm.define "serverdatosPablo" do |db1|
    db1.vm.hostname = "serverdatosPablo"
    db1.vm.network "private_network", ip: "192.168.50.31", virtualbox__intnet: INTNET
    db1.vm.provider "virtualbox" do |vb|
      vb.memory = "1024"
      vb.cpus = 1
      vb.linked_clone = true
    end
    db1.vm.provision "shell", path: "scripts/galera.sh", args: ["192.168.50.31", "serverdatosPablo", "true"]
  end

  config.vm.define "serverdatos2Pablo" do |db2|
    db2.vm.hostname = "serverdatos2Pablo"
    db2.vm.network "private_network", ip: "192.168.50.32", virtualbox__intnet: INTNET
    db2.vm.provider "virtualbox" do |vb|
      vb.memory = "1024"
      vb.cpus = 1
      vb.linked_clone = true
    end
    db2.vm.provision "shell", path: "scripts/galera.sh", args: ["192.168.50.32", "serverdatos2Pablo", "false"]
  end

  config.vm.define "serverdatos3Pablo" do |db3|
    db3.vm.hostname = "serverdatos3Pablo"
    db3.vm.network "private_network", ip: "192.168.50.33", virtualbox__intnet: INTNET
    db3.vm.provider "virtualbox" do |vb|
      vb.memory = "1024"
      vb.cpus = 1
      vb.linked_clone = true
    end
    db3.vm.provision "shell", path: "scripts/galera.sh", args: ["192.168.50.33", "serverdatos3Pablo", "false"]
  end

  # 2. CAPA 3: Balanceador de Base de Datos HAProxy (512 MB RAM)
  config.vm.define "proxyBBDDPablo" do |ha|
    ha.vm.hostname = "proxyBBDDPablo"
    ha.vm.network "private_network", ip: "192.168.50.20", virtualbox__intnet: INTNET
    ha.vm.provider "virtualbox" do |vb|
      vb.memory = "512"
      vb.cpus = 1
      vb.linked_clone = true
    end
    ha.vm.provision "shell", path: "scripts/haproxy.sh"
  end

  # 3. CAPA 2 (BackEnd): Servidor NFS + PHP-FPM (512 MB RAM)
  config.vm.define "serverNFSPablo" do |nfs|
    nfs.vm.hostname = "serverNFSPablo"
    nfs.vm.network "private_network", ip: "192.168.50.13", virtualbox__intnet: INTNET
    nfs.vm.provider "virtualbox" do |vb|
      vb.memory = "512"
      vb.cpus = 1
      vb.linked_clone = true
    end
    nfs.vm.provision "shell", path: "scripts/servernfs.sh"
  end

  # 4. CAPA 2 (BackEnd): Servidores Web Nginx (512 MB RAM cada uno)
  config.vm.define "serverweb1Pablo" do |w1|
    w1.vm.hostname = "serverweb1Pablo"
    w1.vm.network "private_network", ip: "192.168.50.11", virtualbox__intnet: INTNET
    w1.vm.provider "virtualbox" do |vb|
      vb.memory = "512"
      vb.cpus = 1
      vb.linked_clone = true
    end
    w1.vm.provision "shell", path: "scripts/serverweb.sh"
  end

  config.vm.define "serverweb2Pablo" do |w2|
    w2.vm.hostname = "serverweb2Pablo"
    w2.vm.network "private_network", ip: "192.168.50.12", virtualbox__intnet: INTNET
    w2.vm.provider "virtualbox" do |vb|
      vb.memory = "512"
      vb.cpus = 1
      vb.linked_clone = true
    end
    w2.vm.provision "shell", path: "scripts/serverweb.sh"
  end

  # 5. CAPA 1 (Frontend): Balanceador de Carga Nginx (512 MB RAM, único con puerto mapeado)
  config.vm.define "balanceadorPablo" do |bal|
    bal.vm.hostname = "balanceadorPablo"
    bal.vm.network "private_network", ip: "192.168.50.10", virtualbox__intnet: INTNET
    bal.vm.network "forwarded_port", guest: 80, host: 8080
    bal.vm.provider "virtualbox" do |vb|
      vb.memory = "512"
      vb.cpus = 1
      vb.linked_clone = true
    end
    bal.vm.provision "shell", path: "scripts/balanceador.sh"
  end
end
```

</details>

**Captura 1.** Estado de las ocho máquinas y puertos mapeados. Solo el balanceador tiene el puerto `80` expuesto en el `8080` del anfitrión (el `22` es el acceso SSH que Vagrant configura en todas las máquinas).

![Estado de las máquinas de Vagrant](imagenes/c1204df2-529c-4e82-b65b-b12c7df9a476.png)

![Puertos mapeados del balanceador](imagenes/696c6844-e495-4a3d-b437-371237e49e90.png)

---

### 2.2. Capa 4: clúster MariaDB Galera

El script `scripts/galera.sh` se ejecuta en los tres nodos y recibe tres argumentos: la IP del nodo, su nombre y si es el nodo que inicia el clúster (`true` o `false`). Hace lo siguiente:

1. **Instala** `mariadb-server`, `galera-4`, `rsync` y `lsof`. Durante la instalación se crea un `policy-rc.d` temporal que impide que apt arranque MariaDB antes de tener la configuración de Galera (véase el apartado 4).
2. **Configura Galera** en `/etc/mysql/mariadb.conf.d/60-galera.cnf`. El servicio escucha únicamente en la IP de la red interna (`bind-address`), los tres nodos se declaran en `wsrep_cluster_address` y la sincronización de datos se hace con `rsync`:

   ```ini
   [mysqld]
   binlog_format=ROW
   default-storage-engine=innodb
   innodb_autoinc_lock_mode=2
   bind-address=${NODE_IP}

   wsrep_on=ON
   wsrep_provider=/usr/lib/galera/libgalera_smm.so
   wsrep_cluster_name="galera_wp_pablo"
   wsrep_cluster_address="gcomm://${IP_DB1},${IP_DB2},${IP_DB3}"
   wsrep_sst_method=rsync
   wsrep_node_address="${NODE_IP}"
   wsrep_node_name="${NODE_NAME}"
   ```

3. **Comenta el `bind-address` por defecto** de Debian (`127.0.0.1`) en `50-server.cnf`, para que no entre en conflicto con el anterior.
4. **Arranca el nodo.** El primero (`serverdatosPablo`) ejecuta `galera_new_cluster` solo si Galera no está activo todavía (comprueba `wsrep_ready`). Los otros dos reinician MariaDB y se unen al clúster. En ambos casos el script espera a que el nodo llegue al estado `Synced` y, si no lo consigue, muestra el log de MariaDB.
5. **Crea la base de datos y los usuarios** (solo en el primer nodo; el clúster los replica al resto). El usuario de WordPress solo puede conectarse desde la IP de HAProxy, y se crea un usuario sin privilegios para las comprobaciones de estado de HAProxy:

   ```sql
   CREATE DATABASE IF NOT EXISTS `wordpress_db` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
   CREATE USER IF NOT EXISTS 'wp_user'@'192.168.50.20' IDENTIFIED BY '********';
   GRANT ALL PRIVILEGES ON `wordpress_db`.* TO 'wp_user'@'192.168.50.20';
   CREATE USER IF NOT EXISTS 'haproxy_check'@'192.168.50.20';
   ```

<details>
<summary>Ver scripts/galera.sh completo</summary>

```bash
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
  # MariaDB puede estar corriendo SIN Galera (arrancado por apt con la config por defecto),
  # así que no basta con el ping: se comprueba que wsrep esté realmente activo.
  READY=""
  if mysqladmin ping --silent 2>/dev/null; then
    READY=$(mysql -u root -N -e "SHOW STATUS LIKE 'wsrep_ready'" 2>/dev/null | awk '{print $2}')
  fi
  if [ "$READY" != "ON" ]; then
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
```

</details>

**Captura 2.** Estado del clúster en los tres nodos: `wsrep_cluster_size = 3`, `Primary` y `Synced`.

![Estado del clúster Galera](imagenes/84806f58-19aa-427b-a04d-6dc891b5f14e.png)

---

### 2.3. Capa 3: balanceador de base de datos HAProxy

El script `scripts/haproxy.sh` instala HAProxy y escribe un bloque `listen galera_cluster` en modo TCP sobre `192.168.50.20:3306`, con reparto `roundrobin` y comprobación de estado de cada nodo con `option mysql-check`:

```text
listen galera_cluster
    bind 192.168.50.20:3306
    mode tcp
    balance roundrobin
    option mysql-check user haproxy_check
    server serverdatosPablo  192.168.50.31:3306 check inter 2000 rise 2 fall 3
    server serverdatos2Pablo 192.168.50.32:3306 check inter 2000 rise 2 fall 3
    server serverdatos3Pablo 192.168.50.33:3306 check inter 2000 rise 2 fall 3
```

Cada nodo se comprueba cada 2 segundos (`inter 2000`). Se marca como activo tras 2 comprobaciones correctas (`rise 2`) y como caído tras 3 fallidas (`fall 3`). HAProxy deja de enviar conexiones a los nodos caídos. Antes de reiniciar el servicio, el script valida la configuración con `haproxy -c`.

<details>
<summary>Ver scripts/haproxy.sh completo</summary>

```bash
#!/bin/bash
set -e

source /vagrant/.env
export DEBIAN_FRONTEND=noninteractive

apt-get update -y
apt-get install -y haproxy

# Configurar HAProxy para balancear MariaDB Galera con comprobación de estado
cat << EOH > /etc/haproxy/haproxy.cfg
global
    log /dev/log local0
    log /dev/log local1 notice
    chroot /var/lib/haproxy
    stats socket /run/haproxy/admin.sock mode 660 level admin
    stats timeout 30s
    user haproxy
    group haproxy
    daemon

defaults
    log     global
    mode    tcp
    option  tcplog
    option  dontlognull
    timeout connect 5000ms
    timeout client  50000ms
    timeout server  50000ms

listen galera_cluster
    bind ${IP_HAPROXY}:3306
    mode tcp
    balance roundrobin
    option mysql-check user ${HAPROXY_CHECK_USER}
    server serverdatosPablo  ${IP_DB1}:3306 check inter 2000 rise 2 fall 3
    server serverdatos2Pablo ${IP_DB2}:3306 check inter 2000 rise 2 fall 3
    server serverdatos3Pablo ${IP_DB3}:3306 check inter 2000 rise 2 fall 3
EOH

haproxy -c -f /etc/haproxy/haproxy.cfg
systemctl restart haproxy
systemctl enable haproxy
```

</details>

**Captura 3.** Seis conexiones a través de HAProxy desde `serverNFSPablo`: los tres nodos responden por turnos. El último intento, directo al nodo 1 (`192.168.50.31`), es rechazado con el error `1130 - Host '192.168.50.13' is not allowed to connect`, porque `wp_user` solo existe para la IP de HAProxy (`192.168.50.20`). El mensaje de TLS que lo acompaña es solo el contexto con el que el cliente de MariaDB muestra el error del servidor.

![Reparto de conexiones por HAProxy y acceso directo denegado](imagenes/5081bca7-b948-485b-bc1b-ca11fbe5bd3c.png)

---

### 2.4. Capa 2: servidor NFS y PHP-FPM

El script `scripts/servernfs.sh` centraliza el código de WordPress y la ejecución de PHP:

- **WordPress y `wp-config.php`:** descarga WordPress en `/var/www/wordpress` (solo si no existe) y genera `wp-config.php` con la conexión a `192.168.50.20:3306` (HAProxy), claves de seguridad generadas una única vez y soporte para las cabeceras `HTTP_X_FORWARDED_PROTO` y `HTTP_X_FORWARDED_HOST`, que envía el balanceador.
- **NFS:** exporta `/var/www/wordpress` únicamente a `192.168.50.11` y `192.168.50.12`, con `root_squash`:

  ```text
  /var/www/wordpress 192.168.50.11(rw,sync,no_subtree_check,root_squash) 192.168.50.12(rw,sync,no_subtree_check,root_squash)
  ```

- **PHP-FPM por TCP:** modifica el pool `www.conf` para escuchar en `192.168.50.13:9000` y restringe las conexiones con `listen.allowed_clients = 192.168.50.11,192.168.50.12`, de modo que solo los dos servidores web pueden usar el motor PHP.
- **Subida de ficheros:** eleva los límites de PHP (`upload_max_filesize` y `post_max_size` a 64 MB) para poder subir imágenes desde WordPress.

<details>
<summary>Ver scripts/servernfs.sh completo</summary>

```bash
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
```

</details>

**Captura 4.** `exportfs -v` muestra la carpeta exportada solo a `.11` y `.12` con `root_squash`, y `ss -tlnp` muestra PHP-FPM escuchando por TCP en `192.168.50.13:9000`.

![NFS con root_squash y PHP-FPM en el puerto 9000](imagenes/8234c1c4-52cd-405b-a04c-55ab178bd899.png)

---

### 2.5. Capa 2: servidores web Nginx

Los dos servidores comparten el mismo script, `scripts/serverweb.sh`:

- **Montaje NFS persistente:** añade la entrada correspondiente a `/etc/fstab` (con `_netdev` y `nofail`) y monta `/var/www/wordpress`, con varios reintentos por si el servidor NFS tarda en estar disponible.
- **Cabecera identificativa:** `add_header X-Served-By $hostname always;` indica qué servidor ha respondido cada petición. Linux muestra el hostname en minúsculas, por lo que aparece como `serverweb1pablo` y `serverweb2pablo`.
- **IP real del visitante:** `set_real_ip_from 192.168.50.10;` junto con `real_ip_header X-Forwarded-For;` hace que los logs registren la IP del visitante y no la del balanceador.
- **Ejecución de PHP:** las peticiones `.php` se envían al motor PHP-FPM con `fastcgi_pass 192.168.50.13:9000;`.

<details>
<summary>Ver scripts/serverweb.sh completo</summary>

```bash
#!/bin/bash
set -e

source /vagrant/.env
export DEBIAN_FRONTEND=noninteractive

apt-get update -y
apt-get install -y nginx nfs-common

# 1. Montar carpeta de WordPress por NFS y hacerla persistente en /etc/fstab
mkdir -p /var/www/wordpress
FSTAB_LINE="${IP_NFS}:/var/www/wordpress /var/www/wordpress nfs defaults,_netdev,nofail 0 0"
if ! grep -Fq "${IP_NFS}:/var/www/wordpress" /etc/fstab; then
  echo "$FSTAB_LINE" >> /etc/fstab
fi
systemctl daemon-reload

for i in $(seq 1 10); do
  mountpoint -q /var/www/wordpress && break
  mount /var/www/wordpress && break
  sleep 3
done
if ! mountpoint -q /var/www/wordpress; then
  echo "ERROR: no se pudo montar ${IP_NFS}:/var/www/wordpress" >&2
  exit 1
fi

# 2. Configurar Nginx: IP real del visitante, cabecera con hostname y PHP-FPM por TCP
cat << EONG > /etc/nginx/sites-available/wordpress
server {
    listen 80;
    server_name _;

    root /var/www/wordpress;
    index index.php index.html;

    client_max_body_size 64M;

    # Obtener IP real del cliente detrás del balanceador
    set_real_ip_from ${IP_BALANCER};
    real_ip_header X-Forwarded-For;
    real_ip_recursive on;

    # Cabecera con el hostname del servidor que responde
    add_header X-Served-By \$hostname always;

    location / {
        try_files \$uri \$uri/ /index.php?\$args;
    }

    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass ${IP_NFS}:9000;
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        include fastcgi_params;
    }

    location ~ /\.ht {
        deny all;
    }
}
EONG

rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/wordpress /etc/nginx/sites-enabled/wordpress

nginx -t
systemctl restart nginx
systemctl enable nginx
```

</details>

**Captura 5.** Los dos servidores web tienen montado `192.168.50.13:/var/www/wordpress`.

![Montaje NFS en los dos servidores web](imagenes/117b4c6e-fe3f-4488-845b-d2d91e4d4e30.png)

---

### 2.6. Capa 1: balanceador de carga Nginx

El script `scripts/balanceador.sh` define un bloque `upstream` con los dos servidores web:

```nginx
upstream backend_web {
    server 192.168.50.11:80 max_fails=2 fail_timeout=10s;
    server 192.168.50.12:80 max_fails=2 fail_timeout=10s;
}
```

Con `max_fails=2` y `fail_timeout=10s`, un servidor que falla dos veces seguidas se retira del reparto durante 10 segundos. Además, `proxy_connect_timeout 2s` y `proxy_next_upstream` hacen que, si un servidor está apagado, la petición pase enseguida al otro sin que el visitante note la caída. El balanceador reenvía las cabeceras `Host`, `X-Real-IP`, `X-Forwarded-For`, `X-Forwarded-Proto` y `X-Forwarded-Host`, necesarias para que WordPress genere bien las URL con el puerto `8080`.

También define un formato de log (`upstream_log`) que registra `$upstream_addr`, es decir, el servidor web que atendió cada petición, en `/var/log/nginx/access.log`.

<details>
<summary>Ver scripts/balanceador.sh completo</summary>

```bash
#!/bin/bash
set -e

source /vagrant/.env
export DEBIAN_FRONTEND=noninteractive

apt-get update -y
apt-get install -y nginx

# 1. Formato de log personalizado para mostrar a qué servidor web se envía cada petición
cat << EOLOG > /etc/nginx/conf.d/upstream_log.conf
log_format upstream_log '\$remote_addr - \$remote_user [\$time_local] '
                        '"\$request" \$status \$body_bytes_sent '
                        '"\$http_referer" "\$http_user_agent" '
                        'upstream="\$upstream_addr"';
EOLOG

# 2. Configurar balanceador de carga con detección de caídas
cat << EOB > /etc/nginx/sites-available/balancer
upstream backend_web {
    server ${IP_WEB1}:80 max_fails=2 fail_timeout=10s;
    server ${IP_WEB2}:80 max_fails=2 fail_timeout=10s;
}

server {
    listen 80;
    server_name _;

    client_max_body_size 64M;
    access_log /var/log/nginx/access.log upstream_log;

    location / {
        proxy_pass http://backend_web;
        # Si un servidor web está apagado, pasar rápido al otro
        proxy_connect_timeout 2s;
        proxy_next_upstream error timeout http_502 http_503 http_504;
        proxy_set_header Host \$http_host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-Host \$http_host;
    }
}
EOB

rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/balancer /etc/nginx/sites-enabled/balancer

nginx -t
systemctl restart nginx
systemctl enable nginx
```

</details>

**Captura 6.** Cuatro peticiones consecutivas: la cabecera `X-Served-By` alterna entre los dos servidores web y el log del balanceador muestra `upstream="192.168.50.11:80"` y `192.168.50.12:80` por turnos. El código `302` se debe a que, en ese momento, WordPress aún no estaba instalado y redirigía al instalador. La IP `10.0.2.2` es la dirección con la que VirtualBox presenta el equipo anfitrión a la máquina virtual.

![Balanceo HTTP y log del balanceador](imagenes/1664cf60-1bcd-4419-ab3d-734c4805c9a8.png)

---

### 2.7. Instalación y personalización de WordPress

Con la infraestructura en marcha, se accede desde el navegador del anfitrión a `http://localhost:8080` y se completa el instalador de WordPress, poniendo el nombre del autor en el título del sitio:

![Instalador de WordPress](imagenes/35502f15-9809-46da-90cb-3bef385984b3.png)

A continuación se activa un tema distinto al predeterminado y se publica una entrada propia. El sitio personalizado responde en `http://localhost:8080`:

![Portada de WordPress personalizada](imagenes/d47a7b58-1b57-42c6-a289-8de7a7f415d6.png)

El escritorio de administración muestra el título del sitio, la entrada publicada y el tema activo:

![Escritorio de WordPress](imagenes/b6897a0c-1a35-4bb3-95ec-7f9c04972e4e.png)

---

### 2.8. Pruebas de alta disponibilidad

**Caída de un servidor web.** Se apaga `serverweb1Pablo` y se lanzan cuatro peticiones: todas las responde `serverweb2pablo`, sin pérdida de servicio. Después se vuelve a arrancar con `--no-provision` para no ejecutar de nuevo los scripts.

```powershell
vagrant halt serverweb1Pablo
1..4 | ForEach-Object { curl.exe -sI http://localhost:8080 | Select-String "X-Served-By" }
vagrant up serverweb1Pablo --no-provision
```

**Captura 7.** Respuestas únicamente desde `serverweb2pablo` mientras `serverweb1Pablo` está apagado.

![Caída de serverweb1Pablo](imagenes/c1ad2fe1-d816-40fa-bcbb-3b0a20e5ed1e.png)

**Caída de un nodo del clúster.** Con `serverdatos3Pablo` apagado, HAProxy deja de enviarle conexiones y WordPress sigue funcionando. Al arrancarlo de nuevo, el nodo se sincroniza con el clúster y recibe las entradas publicadas durante su ausencia (mediante SST o IST).

```powershell
vagrant halt serverdatos3Pablo
# Publicar una entrada nueva en WordPress y comprobar que el sitio funciona
vagrant up serverdatos3Pablo --no-provision
"SHOW STATUS LIKE 'wsrep_cluster_size';" | vagrant ssh serverdatos3Pablo -c "sudo mysql"
"SELECT post_title FROM wordpress_db.wp_posts WHERE post_status='publish';" | vagrant ssh serverdatos3Pablo -c "sudo mysql"
```

---

## 3. Cómo volver a arrancar el clúster Galera tras apagar todas las máquinas

Si se apagan las ocho máquinas (por ejemplo, con `vagrant halt`), un clúster MariaDB Galera **no puede arrancar** con un simple `systemctl start mariadb` en cualquier nodo: ningún nodo sabe cuál tiene el estado más reciente de los datos, y esa protección evita el *split-brain*. El procedimiento es el siguiente:

1. **Arrancar las máquinas sin volver a aprovisionarlas** (nunca con `vagrant provision` después de un apagado completo):

   ```bash
   vagrant up --no-provision
   ```

2. **Identificar el último nodo que se apagó.** En cada nodo (`serverdatosPablo`, `serverdatos2Pablo` y `serverdatos3Pablo`) se consulta el fichero `grastate.dat`:

   ```bash
   sudo cat /var/lib/mysql/grastate.dat
   ```

   Hay que elegir el nodo que tenga `safe_to_bootstrap: 1`. Si todos tienen `0` (por un apagado brusco), se elige el que tenga el valor `seqno` más alto y se cambia manualmente en su fichero a `safe_to_bootstrap: 1`.

3. **Inicializar el clúster únicamente en ese nodo:**

   ```bash
   sudo galera_new_cluster
   ```

4. **Arrancar MariaDB en los otros dos nodos** para que se unan y se sincronicen:

   ```bash
   sudo systemctl restart mariadb
   ```

5. **Comprobar el estado del clúster.** `wsrep_cluster_size` debe volver a ser `3` y el estado, `Synced`:

   ```bash
   sudo mysql -e "SHOW STATUS LIKE 'wsrep_cluster_size'; SHOW STATUS LIKE 'wsrep_local_state_comment';"
   ```

---

## 4. Problemas encontrados y cómo se resolvieron

- **MariaDB fallaba al instalarse en los nodos del clúster.** El paquete de Debian arranca MariaDB nada más instalarse, antes de que el script escriba la configuración de Galera, y ese arranque fallaba (`Job for mariadb.service failed`), con lo que el aprovisionamiento se detenía. Se resolvió creando un `policy-rc.d` temporal que impide el arranque automático de servicios durante `apt-get install`; después, el script escribe la configuración y arranca MariaDB él mismo.
- **El primer nodo funcionaba como MariaDB suelto, sin Galera.** Como apt había arrancado el servicio, la comprobación `mysqladmin ping` del script daba por bueno el nodo y se saltaba `galera_new_cluster`; el puerto `4567` de Galera no llegaba a abrirse y los demás nodos no encontraban ningún clúster al que unirse (`failed to reach primary view`). Se resolvió comprobando `wsrep_ready` en lugar de solo el `ping` y esperando a que cada nodo llegue al estado `Synced`.
- **Conflicto de `bind-address` en MariaDB sobre Debian 12.** El fichero `/etc/mysql/mariadb.conf.d/50-server.cnf` define `bind-address = 127.0.0.1`, lo que impedía que los nodos se comunicaran por la red interna. Se resolvió comentando esa línea con `sed` y estableciendo la IP interna en `60-galera.cnf`.
- **Idempotencia del aprovisionamiento.** Al ejecutar de nuevo `vagrant provision`, la descarga de WordPress o la escritura en `/etc/fstab` podían duplicar líneas o fallar. Se solucionó con comprobaciones condicionales (`if [ ! -f ... ]`, `grep -Fq`, `mountpoint -q` y `CREATE USER IF NOT EXISTS`).
- **Error de sintaxis en la descarga de WordPress.** Al revisar `servernfs.sh` se detectó que la URL del `curl` había quedado con formato de enlace de Markdown (`[<https://...>](<https://...>)`), lo que rompe el script en Bash. Se corrigió dejando una URL normal.
- **Redirecciones de WordPress detrás del balanceador.** Al acceder por el puerto mapeado `8080`, las redirecciones internas perdían el puerto si Nginx no reenviaba el `Host` original. Se resolvió con `proxy_set_header Host $http_host;` y `X-Forwarded-Host` en el balanceador, junto con el bloque correspondiente en `wp-config.php`.
- **El navegador no abría `http://localhost:8080`.** El navegador convertía la dirección en `https://localhost:8443` (modo «solo HTTPS») y mostraba `ERR_CONNECTION_REFUSED`, porque en ese puerto no escucha nada. Se resolvió escribiendo la dirección completa con `http://` y desactivando ese modo en el navegador.
- **Comillas en PowerShell.** Los comandos de comprobación con comillas escapadas (`\"`) no funcionan igual en PowerShell que en Bash. Se resolvió pasando las sentencias SQL por tubería (`"SQL" | vagrant ssh nodo -c "sudo mysql"`) y usando `curl.exe`, porque `curl` es un alias de otro comando en PowerShell.

---

## 5. Bibliografía y uso de herramientas de IA

- **Documentación oficial de Vagrant:** <https://developer.hashicorp.com/vagrant/docs>
- **Documentación oficial de MariaDB Galera Cluster:** <https://mariadb.com/kb/en/galera-cluster/>
- **Documentación de Galera Cluster:** <https://galeracluster.com/library/documentation/>
- **Documentación oficial de HAProxy:** <https://www.haproxy.org/>
- **Documentación oficial de Nginx:** <https://nginx.org/en/docs/>

**Uso de herramientas de inteligencia artificial:**

- **Gemini, 8 de diciembre:** apoyo para elaborar el esquema en ASCII de la estructura.
- **Claude, 10 de diciembre:** apoyo para diagnosticar los errores de aprovisionamiento del clúster Galera y revisar los scripts.
