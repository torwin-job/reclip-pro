#!/bin/bash
set -e
cd "$(dirname "$0")"

# Check prerequisites
missing=""

if ! command -v python3 &> /dev/null; then
    missing="$missing python3"
fi

if ! command -v ffmpeg &> /dev/null; then
    missing="$missing ffmpeg"
fi

if [ -n "$missing" ]; then
    echo "Missing required tools:$missing"
    echo ""
    if command -v brew &> /dev/null; then
        echo "Install with:  brew install$missing"
    elif command -v apt &> /dev/null; then
        echo "Install with:  sudo apt install$missing"
    else
        echo "Please install:$missing"
    fi
    exit 1
fi

# Set up venv and install Python deps
if [ ! -d "venv" ]; then
    echo "Setting up virtual environment..."
    python3 -m venv venv
fi

source venv/bin/activate
python -m ensurepip --upgrade >/dev/null 2>&1 || true
python -m pip install --upgrade pip >/dev/null 2>&1 || true

if [ -f "requirements.txt" ]; then
    python -m pip install -q -r requirements.txt
else
    echo "requirements.txt not found"
    exit 1
fi

PORT="${PORT:-8899}"
HOST="${HOST:-0.0.0.0}"
export PORT
export HOST

LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"

echo ""
echo "  ReClip Pro is running:"
echo "  Local:   http://localhost:$PORT"
if [ "$HOST" = "0.0.0.0" ] && [ -n "$LAN_IP" ]; then
    echo "  Network: http://$LAN_IP:$PORT"
fi
echo ""
python3 app.py
