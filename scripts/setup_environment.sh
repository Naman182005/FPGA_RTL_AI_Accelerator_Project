cd "$(dirname "$0")/.." || exit 1
exec "${PYTHON:-python3}" scripts/setup_environment.py "$@"
