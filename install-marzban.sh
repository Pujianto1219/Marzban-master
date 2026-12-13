#!/usr/bin/env bash
set -euo pipefail

# Marzban All-in-One Installer (Domain + SSL + Nginx Multiplexing 443/80 + Multi-Protocol Xray)
# Repo: https://github.com/Pujianto1219/Marzban

if [[ $EUID -ne 0 ]]; then
  echo "Harap jalankan skrip ini sebagai root (sudo bash install-marzban.sh)."
  exit 1
fi

echo "============================================================"
echo "  Marzban All-in-One Installer (Pujianto1219/Marzban)"
echo "  Domain + SSL + Nginx (443 & 80) + VMess/VLESS/Trojan"
echo "  Transport: WebSocket (TLS/Non-TLS), HTTPUpgrade, gRPC"
echo "============================================================"
echo ""

read -rp "Masukkan domain VPS (contoh: panel.domainkamu.com): " DOMAIN
DOMAIN=$(echo "$DOMAIN" | tr -d '[:space:]')
if [[ -z "$DOMAIN" || "$DOMAIN" != *.* ]]; then
  echo "Error: Domain tidak valid."
  exit 1
fi

read -rp "Masukkan email untuk SSL Let's Encrypt: " EMAIL
EMAIL=$(echo "$EMAIL" | tr -d '[:space:]')
if [[ -z "$EMAIL" || "$EMAIL" != *@* ]]; then
  echo "Error: Email tidak valid."
  exit 1
fi

echo "[1/6] Memasang paket dependensi (curl, nginx, certbot, docker)..."
apt-get update -y
apt-get install -y curl nginx certbot ca-certificates

if ! command -v docker >/dev/null 2>&1; then
  curl -fsSL https://get.docker.com | sh
fi

systemctl enable docker >/dev/null 2>&1 || true
systemctl start docker

echo "[2/6] Menerbitkan sertifikat SSL Let's Encrypt untuk $DOMAIN..."
systemctl stop nginx >/dev/null 2>&1 || true
certbot certonly --standalone --non-interactive --agree-tos --email "$EMAIL" -d "$DOMAIN"

mkdir -p /opt/marzban /var/lib/marzban/certs
cp "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" /var/lib/marzban/certs/fullchain.pem
cp "/etc/letsencrypt/live/$DOMAIN/privkey.pem" /var/lib/marzban/certs/key.pem

# Auto-sync SSL hook saat Certbot memperbarui sertifikat
cat << HOOK > /etc/letsencrypt/renewal-hooks/deploy/marzban-ssl-sync.sh
#!/usr/bin/env bash
cp "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" /var/lib/marzban/certs/fullchain.pem
cp "/etc/letsencrypt/live/$DOMAIN/privkey.pem" /var/lib/marzban/certs/key.pem
systemctl reload nginx || true
HOOK
chmod +x /etc/letsencrypt/renewal-hooks/deploy/marzban-ssl-sync.sh

echo "[3/6] Menyiapkan Docker Compose & konfigurasi Marzban (.env)..."
IMAGE="pujianto1219/marzban:latest"
if ! docker pull "$IMAGE" >/dev/null 2>&1; then
  if docker pull "ghcr.io/pujianto1219/marzban:latest" >/dev/null 2>&1; then
    IMAGE="ghcr.io/pujianto1219/marzban:latest"
  else
    echo "Info: Image $IMAGE belum dipublish di registry, menggunakan fallback gozargah/marzban:latest."
    IMAGE="gozargah/marzban:latest"
    docker pull "$IMAGE"
  fi
fi

cat << COMPOSEEOF > /opt/marzban/docker-compose.yml
services:
  marzban:
    image: $IMAGE
    restart: always
    env_file: .env
    network_mode: host
    volumes:
      - /var/lib/marzban:/var/lib/marzban
COMPOSEEOF

cat << ENVEOF > /opt/marzban/.env
UVICORN_HOST = "127.0.0.1"
UVICORN_PORT = 8000
XRAY_JSON = "/var/lib/marzban/xray_config.json"
XRAY_SUBSCRIPTION_URL_PREFIX = "https://$DOMAIN"
SQLALCHEMY_DATABASE_URL = "sqlite:////var/lib/marzban/db.sqlite3"
ENVEOF

echo "[4/6] Menulis konfigurasi Xray multi-protokol (WS, HTTPUpgrade, gRPC, SS)..."
cat << 'XRAYEOF' > /var/lib/marzban/xray_config.json
{
  "log": {
    "loglevel": "warning"
  },
  "routing": {
    "rules": [
      {
        "ip": [
          "geoip:private"
        ],
        "outboundTag": "BLOCK",
        "type": "field"
      }
    ]
  },
  "inbounds": [
    {
      "tag": "VMESS WS",
      "listen": "127.0.0.1",
      "port": 10001,
      "protocol": "vmess",
      "settings": {
        "clients": []
      },
      "streamSettings": {
        "network": "ws",
        "wsSettings": {
          "path": "/vmess"
        },
        "security": "none"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    },
    {
      "tag": "VLESS WS",
      "listen": "127.0.0.1",
      "port": 10002,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "ws",
        "wsSettings": {
          "path": "/vless"
        },
        "security": "none"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    },
    {
      "tag": "TROJAN WS",
      "listen": "127.0.0.1",
      "port": 10003,
      "protocol": "trojan",
      "settings": {
        "clients": []
      },
      "streamSettings": {
        "network": "ws",
        "wsSettings": {
          "path": "/trojan"
        },
        "security": "none"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    },
    {
      "tag": "VMESS HTTPUPGRADE",
      "listen": "127.0.0.1",
      "port": 10011,
      "protocol": "vmess",
      "settings": {
        "clients": []
      },
      "streamSettings": {
        "network": "httpupgrade",
        "httpupgradeSettings": {
          "path": "/vmess-hu"
        },
        "security": "none"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    },
    {
      "tag": "VLESS HTTPUPGRADE",
      "listen": "127.0.0.1",
      "port": 10012,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "httpupgrade",
        "httpupgradeSettings": {
          "path": "/vless-hu"
        },
        "security": "none"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    },
    {
      "tag": "TROJAN HTTPUPGRADE",
      "listen": "127.0.0.1",
      "port": 10013,
      "protocol": "trojan",
      "settings": {
        "clients": []
      },
      "streamSettings": {
        "network": "httpupgrade",
        "httpupgradeSettings": {
          "path": "/trojan-hu"
        },
        "security": "none"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    },
    {
      "tag": "VMESS GRPC",
      "listen": "127.0.0.1",
      "port": 10021,
      "protocol": "vmess",
      "settings": {
        "clients": []
      },
      "streamSettings": {
        "network": "grpc",
        "grpcSettings": {
          "serviceName": "vmess-grpc"
        },
        "security": "none"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    },
    {
      "tag": "VLESS GRPC",
      "listen": "127.0.0.1",
      "port": 10022,
      "protocol": "vless",
      "settings": {
        "clients": [],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "grpc",
        "grpcSettings": {
          "serviceName": "vless-grpc"
        },
        "security": "none"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    },
    {
      "tag": "TROJAN GRPC",
      "listen": "127.0.0.1",
      "port": 10023,
      "protocol": "trojan",
      "settings": {
        "clients": []
      },
      "streamSettings": {
        "network": "grpc",
        "grpcSettings": {
          "serviceName": "trojan-grpc"
        },
        "security": "none"
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    },
    {
      "tag": "SHADOWSOCKS TCP",
      "listen": "0.0.0.0",
      "port": 1080,
      "protocol": "shadowsocks",
      "settings": {
        "clients": [],
        "network": "tcp,udp"
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "DIRECT"
    },
    {
      "protocol": "blackhole",
      "tag": "BLOCK"
    }
  ]
}
XRAYEOF

echo "[5/6] Mengonfigurasi Nginx Reverse Proxy (Port 443 TLS & Port 80 Non-TLS)..."
cat << 'NGINXEOF' > /etc/nginx/sites-available/marzban.conf
# Marzban Multi-Protocol Nginx Reverse Proxy (Port 80 Non-TLS & Port 443 TLS)
# Replace __DOMAIN__ with your actual domain name.

server {
    listen 80;
    listen [::]:80;
    server_name __DOMAIN__;

    # --- WebSocket Non-TLS (Port 80) ---
    location = /vmess {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10001;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location = /vless {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10002;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location = /trojan {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10003;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    # --- HTTPUpgrade Non-TLS (Port 80) ---
    location = /vmess-hu {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10011;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location = /vless-hu {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10012;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location = /trojan-hu {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10013;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    # Redirect normal HTTP traffic to HTTPS
    location / {
        return 301 https://$host$request_uri;
    }
}

server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name __DOMAIN__;

    ssl_certificate /var/lib/marzban/certs/fullchain.pem;
    ssl_certificate_key /var/lib/marzban/certs/key.pem;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;

    # --- WebSocket TLS (Port 443) ---
    location = /vmess {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10001;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location = /vless {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10002;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location = /trojan {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10003;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    # --- HTTPUpgrade TLS (Port 443) ---
    location = /vmess-hu {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10011;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location = /vless-hu {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10012;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    location = /trojan-hu {
        if ($http_upgrade != "websocket") { return 404; }
        proxy_redirect off;
        proxy_pass http://127.0.0.1:10013;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    }

    # --- gRPC TLS (Port 443, HTTP/2) ---
    location ^~ /vmess-grpc {
        if ($content_type !~ "application/grpc") { return 404; }
        client_max_body_size 0;
        client_body_timeout 1071906480m;
        send_timeout 1071906480m;
        lingering_close always;
        grpc_read_timeout 1071906480m;
        grpc_send_timeout 1071906480m;
        grpc_set_header Host $host;
        grpc_set_header X-Real-IP $remote_addr;
        grpc_pass grpc://127.0.0.1:10021;
    }

    location ^~ /vless-grpc {
        if ($content_type !~ "application/grpc") { return 404; }
        client_max_body_size 0;
        client_body_timeout 1071906480m;
        send_timeout 1071906480m;
        lingering_close always;
        grpc_read_timeout 1071906480m;
        grpc_send_timeout 1071906480m;
        grpc_set_header Host $host;
        grpc_set_header X-Real-IP $remote_addr;
        grpc_pass grpc://127.0.0.1:10022;
    }

    location ^~ /trojan-grpc {
        if ($content_type !~ "application/grpc") { return 404; }
        client_max_body_size 0;
        client_body_timeout 1071906480m;
        send_timeout 1071906480m;
        lingering_close always;
        grpc_read_timeout 1071906480m;
        grpc_send_timeout 1071906480m;
        grpc_set_header Host $host;
        grpc_set_header X-Real-IP $remote_addr;
        grpc_pass grpc://127.0.0.1:10023;
    }

    # --- Marzban Panel, API, WebSocket Logs & Subscriptions ---
    location / {
        proxy_pass http://127.0.0.1:8000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
NGINXEOF

sed -i "s/__DOMAIN__/$DOMAIN/g" /etc/nginx/sites-available/marzban.conf
rm -f /etc/nginx/sites-enabled/default
ln -sf /etc/nginx/sites-available/marzban.conf /etc/nginx/sites-enabled/marzban.conf

nginx -t
systemctl enable nginx
systemctl restart nginx

echo "[6/6] Menjalankan Marzban & memasang CLI..."
cd /opt/marzban
docker compose up -d

if ! command -v marzban >/dev/null 2>&1; then
  cat << 'CLIEOF' > /usr/local/bin/marzban
#!/usr/bin/env bash
cd /opt/marzban
case "${1:-}" in
  up) docker compose up -d ;;
  down) docker compose down ;;
  restart) docker compose restart ;;
  logs) docker compose logs -f ;;
  status) docker compose ps ;;
  cli) shift; docker compose exec -T marzban marzban-cli "$@" ;;
  *) echo "Usage: marzban {up|down|restart|logs|status|cli ...}" ;;
esac
CLIEOF
  chmod +x /usr/local/bin/marzban
fi

echo ""
echo "============================================================"
echo "  INSTALASI SELESAI!"
echo "============================================================"
echo "Dashboard URL : https://$DOMAIN/dashboard/"
echo ""
echo "Buat akun admin sekarang dengan perintah:"
echo "  cd /opt/marzban && docker compose exec marzban marzban-cli admin create --sudo"
echo ""
echo "Ringkasan Path & Port (Semua lewat Nginx Port 443 TLS & 80 Non-TLS):"
echo "  - VMess WS          : /vmess       (443 TLS & 80 Non-TLS)"
echo "  - VLESS WS          : /vless       (443 TLS & 80 Non-TLS)"
echo "  - Trojan WS         : /trojan      (443 TLS & 80 Non-TLS)"
echo "  - VMess HTTPUpgrade : /vmess-hu    (443 TLS & 80 Non-TLS)"
echo "  - VLESS HTTPUpgrade : /vless-hu    (443 TLS & 80 Non-TLS)"
echo "  - Trojan HTTPUpgrade: /trojan-hu   (443 TLS & 80 Non-TLS)"
echo "  - VMess gRPC        : vmess-grpc   (443 TLS)"
echo "  - VLESS gRPC        : vless-grpc   (443 TLS)"
echo "  - Trojan gRPC       : trojan-grpc  (443 TLS)"
echo "  - Shadowsocks       : port 1080    (TCP/UDP)"
echo ""
echo "Penting: Di menu Hosts Marzban, atur Address/SNI/Host = $DOMAIN,"
echo "Port = 443 (Security: TLS) dan tambahkan Host kedua Port = 80 (Security: None)"
echo "untuk inbound WS/HTTPUpgrade agar link TLS & Non-TLS otomatis tersedia."
echo "============================================================"
