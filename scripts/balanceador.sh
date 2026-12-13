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
