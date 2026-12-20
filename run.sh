#!/usr/bin/env bash
# Start Lantern and print the URLs to open.
set -euo pipefail
cd "$(dirname "$0")"

PORT="${LANTERN_PORT:-8787}"

# Prefer a project virtualenv, then any Python on PATH that has Flask.
PY=""
for candidate in .venv/bin/python python3 /usr/bin/python3 /opt/homebrew/bin/python3 /usr/local/bin/python3; do
  if command -v "$candidate" >/dev/null 2>&1 && "$candidate" -c "import flask" 2>/dev/null; then
    PY="$candidate"
    break
  fi
done

if [ -z "$PY" ]; then
  echo "Flask and psutil are required:" >&2
  echo "  python3 -m venv .venv && .venv/bin/pip install -r requirements.txt" >&2
  exit 1
fi

exec "$PY" app.py --port "$PORT" "$@"
