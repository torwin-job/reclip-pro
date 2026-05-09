# ReClip Pro

Self-hosted media downloader with a polished UI, Light/Dark/System themes, and a production-ready Docker stack (`app + nginx`) for personal server deployment.

![Python](https://img.shields.io/badge/python-3.8+-blue)
![License](https://img.shields.io/badge/license-MIT-green)

## Fork Notice

This project is a fork of [averygan/reclip](https://github.com/averygan/reclip/).

## What Changed In This Fork

- Rebranded as **ReClip Pro**
- Production stack added: **Docker Compose + Nginx + Gunicorn**
- Basic Auth and anti-bruteforce controls via Nginx
- Backend hardening (safe JSON parsing, job TTL cleanup, download concurrency guard)
- UI polish and improved visual consistency
- Theme switcher with **Light / Dark / System** modes and saved preference
- Better deployment docs for self-hosted local/VPS use

## Key Features

- Download from 1000+ platforms supported by [yt-dlp](https://github.com/yt-dlp/yt-dlp)
- MP4 video or MP3 audio extraction
- Resolution picker (best-per-resolution)
- Bulk URL processing with deduplication
- Clean single-page UI (no frontend framework/build step)
- Theme modes: Light, Dark, System
- One-command deploy via Docker Compose

## Deployment Options

### A) Docker (fastest)

```bash
cp .env.example .env
```

Set at least:
- `RECLIP_USER`
- `RECLIP_PASSWORD`
- `HOST_PORT` (`80` or `8080`)

### 2) Generate Basic Auth file

```bash
chmod +x scripts/gen-htpasswd.sh
source .env
./scripts/gen-htpasswd.sh "$RECLIP_USER" "$RECLIP_PASSWORD"
```

### 3) Start stack

```bash
docker compose up -d --build
```

Open:
- `http://<server-ip>:<HOST_PORT>`

### B) Non-Docker + systemd (manual)

```bash
# Ubuntu/Debian packages
sudo apt update
sudo apt install -y git python3 python3-venv ffmpeg yt-dlp

# Clone
git clone https://github.com/torwin-job/reclip-pro.git
cd reclip-pro

# Run directly
HOST=0.0.0.0 PORT=8899 RECLIP_USER=void RECLIP_PASSWORD='your-password' ./reclip.sh
```

Then open:
- `http://<server-ip>:8899`

Note: in this mode, browser auth prompt appears for API routes. For full-site auth and stronger protection, use Nginx mode below.

### C) Non-Docker + Nginx + systemd (recommended for VPS/home server)

Use the Ubuntu installer:

```bash
git clone https://github.com/torwin-job/reclip-pro.git
cd reclip-pro
sudo bash scripts/install.sh --password 'your-password' --user void --auth-user void
```

This script installs dependencies, creates a service user, sets up venv, creates systemd unit, writes Nginx config with Basic Auth and rate limits, and starts all services.

Open:
- `http://<server-ip>`

## Security Defaults Included (Docker/Nginx mode)

- Reverse proxy through Nginx only (`app` is internal)
- Basic Auth challenge before app access
- Request throttling (`limit_req`) and connection limits (`limit_conn`)
- Security headers in Nginx
- Background cleanup of old jobs/files (TTL-based)

## Optional Deployment Behind External Proxy

If you already have a global reverse proxy:

- keep this stack internal
- terminate TLS at the outer proxy
- forward traffic to ReClip Pro Nginx service

## Quick Local Dev (Non-Docker)

```bash
# macOS
brew install ffmpeg yt-dlp

# Ubuntu/Debian
# sudo apt update && sudo apt install -y ffmpeg python3 python3-venv
# python3 -m pip install --user yt-dlp

./reclip.sh
```

Then open `http://localhost:8899`.

## Tech Stack

- Backend: Python + Flask
- Runtime: Gunicorn
- Frontend: Vanilla HTML/CSS/JS
- Media engine: yt-dlp + ffmpeg
- Ops: Docker Compose + Nginx

## Disclaimer

This software is for personal use. Make sure your downloads comply with local laws and the terms of service of each platform.

## License

[MIT](LICENSE)
