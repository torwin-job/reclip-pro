#!/usr/bin/env bash
set -euo pipefail

# ReClip Pro installer for Ubuntu/Debian (no Docker).
# Run as root:
#   bash scripts/install.sh --repo https://github.com/torwin-job/reclip-pro.git --user void --password 'StrongPass'

APP_NAME="reclip-pro"
APP_DIR="/opt/${APP_NAME}"
APP_USER="void"
APP_PORT="8899"
PUBLIC_PORT="80"
REPO_URL="https://github.com/torwin-job/reclip-pro.git"
AUTH_USER="void"
AUTH_PASSWORD=""

print_usage() {
  echo "Usage: bash scripts/install.sh --password <value> [options]"
  echo ""
  echo "Options:"
  echo "  --repo <url>        Git repo URL (default: ${REPO_URL})"
  echo "  --user <name>       Linux service user (default: ${APP_USER})"
  echo "  --auth-user <name>  Basic auth username (default: ${AUTH_USER})"
  echo "  --password <value>  Basic auth password (required)"
  echo "  --app-port <port>   Internal app port (default: ${APP_PORT})"
  echo "  --public-port <p>   Nginx port (default: ${PUBLIC_PORT})"
}

require_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "Run this installer as root."
    exit 1
  fi
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo) REPO_URL="$2"; shift 2 ;;
      --user) APP_USER="$2"; shift 2 ;;
      --auth-user) AUTH_USER="$2"; shift 2 ;;
      --password) AUTH_PASSWORD="$2"; shift 2 ;;
      --app-port) APP_PORT="$2"; shift 2 ;;
      --public-port) PUBLIC_PORT="$2"; shift 2 ;;
      -h|--help) print_usage; exit 0 ;;
      *) echo "Unknown arg: $1"; print_usage; exit 1 ;;
    esac
  done

  if [[ -z "${AUTH_PASSWORD}" ]]; then
    echo "--password is required."
    print_usage
    exit 1
  fi
}

install_packages() {
  export DEBIAN_FRONTEND=noninteractive
  apt update
  apt install -y git python3 python3-venv ffmpeg yt-dlp nginx apache2-utils
}

ensure_user() {
  if ! id -u "${APP_USER}" >/dev/null 2>&1; then
    useradd -m -s /bin/bash "${APP_USER}"
  fi
}

fetch_repo() {
  if [[ -d "${APP_DIR}/.git" ]]; then
    git -C "${APP_DIR}" fetch --all --prune
    git -C "${APP_DIR}" reset --hard origin/main
  else
    rm -rf "${APP_DIR}"
    git clone "${REPO_URL}" "${APP_DIR}"
  fi
  chown -R "${APP_USER}:${APP_USER}" "${APP_DIR}"
}

setup_python() {
  sudo -u "${APP_USER}" bash -lc "
    cd '${APP_DIR}'
    python3 -m venv venv
    source venv/bin/activate
    python -m pip install --upgrade pip
    python -m pip install -r requirements.txt
  "
}

write_env() {
  cat > "${APP_DIR}/.env" <<EOF
HOST=127.0.0.1
PORT=${APP_PORT}
RECLIP_USER=${AUTH_USER}
RECLIP_PASSWORD=${AUTH_PASSWORD}
MAX_CONCURRENT_DOWNLOADS=2
JOB_TTL_SECONDS=3600
CLEANUP_INTERVAL_SECONDS=300
EOF
  chown "${APP_USER}:${APP_USER}" "${APP_DIR}/.env"
  chmod 600 "${APP_DIR}/.env"
}

write_systemd() {
  cat > "/etc/systemd/system/${APP_NAME}.service" <<EOF
[Unit]
Description=ReClip Pro
After=network.target

[Service]
Type=simple
User=${APP_USER}
WorkingDirectory=${APP_DIR}
EnvironmentFile=${APP_DIR}/.env
ExecStart=${APP_DIR}/venv/bin/python ${APP_DIR}/app.py
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
}

write_nginx() {
  htpasswd -bc "/etc/nginx/.htpasswd-${APP_NAME}" "${AUTH_USER}" "${AUTH_PASSWORD}"

  cat > "/etc/nginx/sites-available/${APP_NAME}" <<EOF
limit_req_zone \$binary_remote_addr zone=reclip_auth_limit:10m rate=12r/m;
limit_req_zone \$binary_remote_addr zone=reclip_api_limit:10m rate=50r/m;
limit_conn_zone \$binary_remote_addr zone=reclip_conn_limit:10m;

server {
    listen ${PUBLIC_PORT};
    listen [::]:${PUBLIC_PORT};
    server_name _;

    auth_basic "Restricted";
    auth_basic_user_file /etc/nginx/.htpasswd-${APP_NAME};

    add_header X-Frame-Options "DENY" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;
    add_header Permissions-Policy "geolocation=(), microphone=(), camera=()" always;

    location / {
        limit_req zone=reclip_auth_limit burst=20 nodelay;
        limit_conn reclip_conn_limit 20;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_pass http://127.0.0.1:${APP_PORT};
    }

    location /api/ {
        limit_req zone=reclip_api_limit burst=40 nodelay;
        limit_conn reclip_conn_limit 20;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_read_timeout 360s;
        proxy_send_timeout 360s;
        proxy_pass http://127.0.0.1:${APP_PORT};
    }
}
EOF

  ln -sf "/etc/nginx/sites-available/${APP_NAME}" "/etc/nginx/sites-enabled/${APP_NAME}"
  rm -f /etc/nginx/sites-enabled/default
}

start_services() {
  systemctl daemon-reload
  systemctl enable --now "${APP_NAME}.service"
  nginx -t
  systemctl enable --now nginx
}

print_done() {
  echo ""
  echo "ReClip Pro installed."
  echo "Service: systemctl status ${APP_NAME}"
  echo "Logs: journalctl -u ${APP_NAME} -f"
  echo "Open: http://<server-ip>:${PUBLIC_PORT}"
  echo "Login: ${AUTH_USER}"
}

main() {
  require_root
  parse_args "$@"
  install_packages
  ensure_user
  fetch_repo
  setup_python
  write_env
  write_systemd
  write_nginx
  start_services
  print_done
}

main "$@"
