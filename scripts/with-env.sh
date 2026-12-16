#!/bin/sh
# Runs a command with API keys exported from a git-ignored env file (default: ./.env).
# Only lines shaped NAME=value with an upper-case NAME are read; values are never printed.
#   scripts/with-env.sh .build/release/opendive doctor
set -eu
file="${OPENDIVE_ENV_FILE:-$(cd "$(dirname "$0")/.." && pwd)/.env}"
[ -f "$file" ] || { echo "with-env: no env file at $file" >&2; exit 2; }
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in [A-Z]*=*) ;; *) continue ;; esac
  name=${line%%=*}
  case "$name" in *[!A-Z0-9_]*) continue ;; esac
  value=${line#*=}
  case "$value" in \"*\") value=${value#\"}; value=${value%\"} ;; \'*\') value=${value#\'}; value=${value%\'} ;; esac
  export "$name=$value"
done < "$file"
exec "$@"
