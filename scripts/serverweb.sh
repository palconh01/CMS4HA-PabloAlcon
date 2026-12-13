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
