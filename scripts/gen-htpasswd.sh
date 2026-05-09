#!/usr/bin/env bash
set -euo pipefail

if [ "${1:-}" = "" ] || [ "${2:-}" = "" ]; then
  echo "Usage: ./scripts/gen-htpasswd.sh <username> <password>"
  exit 1
fi

USER_NAME="$1"
PASSWORD="$2"
OUTPUT_FILE="${3:-nginx/.htpasswd}"

if command -v openssl >/dev/null 2>&1; then
  HASHED="$(openssl passwd -apr1 "$PASSWORD")"
  printf "%s:%s\n" "$USER_NAME" "$HASHED" > "$OUTPUT_FILE"
  echo "Created $OUTPUT_FILE with Apache MD5 hash."
  exit 0
fi

echo "openssl not found. Install openssl and run again."
exit 1
