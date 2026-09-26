#!/usr/bin/env bash
# sgl.sh - Linux counterpart of sgl.ps1: link data/ saves into place via symlinks

usage() {
    cat <<'EOF'
Usage: sgl.sh [-a] [-c] [-g <name>] [-d <path>] [-h]

  (no args)         List all games
  -a                Process all games
  -g <name>         Process a specific game
  -c                Check all (or specific game with -g) links without making changes
  -d <path>         Path to database file (default: db.json next to the script)
  -h                Show help
EOF
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ALL=0
CHECK=0
GAME=""
DATABASE_PATH=""

while getopts "acg:d:h" opt; do
    case "$opt" in
        a) ALL=1 ;;
        c) CHECK=1 ;;
        g) GAME="$OPTARG" ;;
        d) DATABASE_PATH="$OPTARG" ;;
        h) usage; exit 0 ;;
        *) usage >&2; exit 1 ;;
    esac
done

ENV_FILE="$SCRIPT_DIR/.env"
if [ -f "$ENV_FILE" ]; then
    set -a
    # shellcheck disable=SC1090
    . <(tr -d '\r' < "$ENV_FILE")
    set +a
fi

expand_env() {
    local p="$1"
    local re='\$\{?[A-Za-z_][A-Za-z0-9_]*\}?'
    local i=0 token name val pre
    while [ "$i" -lt 32 ] && [[ "$p" =~ $re ]]; do
        token="${BASH_REMATCH[0]}"
        name="${token#\$}"
        name="${name#\{}"
        name="${name%\}}"
        val="${!name-}"
        pre="${p%%"$token"*}"
        p="$pre$val${p#*"$token"}"
        i=$((i + 1))
    done
    printf '%s' "$p"
}

resolve_path() {
    local p
    p="$(expand_env "$1")"
    p="${p//\\//}"
    # shellcheck disable=SC2088  # literal leading tilde is what we match
    if [[ "$p" == "~" || "$p" == "~/"* ]]; then
        p="$HOME${p#\~}"
    fi
    case "$p" in
        /*) : ;;
        *) p="$SCRIPT_DIR/$p" ;;
    esac
    if command -v realpath >/dev/null 2>&1; then
        # -s: do not resolve symlinks (the link path must stay literal)
        # -m: allow missing components (lexical normalization, like GetFullPath)
        realpath -sm -- "$p" 2>/dev/null || printf '%s' "$p"
    else
        printf '%s' "$p"
    fi
}

json_get() {
    if command -v jq >/dev/null 2>&1; then
        case "$1" in
            names) jq -r '.games[]? | .name' "$DATABASE_PATH" ;;
            entries) jq -r '.games[]? as $g | ($g.paths // {} | to_entries)[]
                | [$g.name, .key, (.value.origin // ""), (.value.linkLinux // ""), (.value.type // "dir")]
                | join("\u001F")' "$DATABASE_PATH" ;;
        esac
    else
        python3 - "$DATABASE_PATH" "$1" <<'PYEOF'
import json, sys

doc = json.load(open(sys.argv[1], encoding="utf-8"))
mode = sys.argv[2]
if mode == "names":
    for g in doc.get("games") or []:
        print(g.get("name") or "")
else:
    sep = "\u001F"
    for g in doc.get("games") or []:
        for key, v in (g.get("paths") or {}).items():
            v = v if isinstance(v, dict) else {}
            print(sep.join([
                g.get("name") or "",
                key,
                v.get("origin") or "",
                v.get("linkLinux") or "",
                v.get("type") or "dir",
            ]))
PYEOF
    fi
}

RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[0;33m'
MAGENTA=$'\033[0;35m'
RESET=$'\033[0m'

status() {
    printf '%s - %s = %s%s\n' "$1" "$2" "$3" "$RESET"
}

new_symlink() {
    local link_raw="$1" target_raw="$2" label="$3" type="${4:-dir}"
    local target link is_file=0 actual
    target="$(resolve_path "$target_raw")"
    link="$(resolve_path "$link_raw")"
    [ "$type" = "file" ] && is_file=1

    if [ -L "$link" ]; then
        actual=$(readlink -- "$link")
        case "$actual" in
            /*) : ;;
            *) actual="$(dirname "$link")/$actual" ;;
        esac
        if command -v realpath >/dev/null 2>&1; then
            actual="$(realpath -sm -- "$actual" 2>/dev/null || printf '%s' "$actual")"
        fi
        if [ "$actual" = "$target" ]; then
            status "$GREEN" "$label" "OK"
            return
        fi
        status "$RED" "$label" "WRONG TARGET"
        if [ "$CHECK" -eq 1 ]; then return; fi
        rm -f -- "$link"
    elif [ -e "$link" ]; then
        status "$YELLOW" "$label" "NOT A LINK"
        if [ "$CHECK" -eq 1 ]; then return; fi
        mv -f -- "$link" "$link.bak"
    else
        status "$RED" "$label" "MISSING"
        if [ "$CHECK" -eq 1 ]; then return; fi
    fi

    if [ "$is_file" -eq 0 ] && [ ! -e "$target" ]; then
        if ! mkdir -p -- "$target" 2>/dev/null; then
            status "$RED" "$label" "FAILED(create origin)"
            return
        fi
    fi

    if ! mkdir -p -- "$(dirname "$link")" 2>/dev/null; then
        status "$RED" "$label" "FAILED(create link)"
        return
    fi

    if ln -s -- "$target" "$link" 2>/dev/null; then
        status "$GREEN" "$label" "CREATED"
    else
        status "$RED" "$label" "FAILED(create link)"
    fi
}

[ -n "$DATABASE_PATH" ] || DATABASE_PATH="$SCRIPT_DIR/db.json"
DATABASE_PATH="$(expand_env "$DATABASE_PATH")"
case "$DATABASE_PATH" in
    /*) : ;;
    *) DATABASE_PATH="$SCRIPT_DIR/$DATABASE_PATH" ;;
esac

if [ ! -f "$DATABASE_PATH" ]; then
    echo "Database not found at $DATABASE_PATH" >&2
    exit 1
fi

if ! NAMES="$(json_get names)"; then
    echo "Database could not be parsed as JSON: $DATABASE_PATH" >&2
    exit 1
fi

if [ "$ALL" -eq 0 ] && [ "$CHECK" -eq 0 ] && [ -z "$GAME" ]; then
    [ -n "$NAMES" ] && printf '%s\n' "$NAMES"
    exit 0
fi

if [ -n "$GAME" ] && ! printf '%s\n' "$NAMES" | grep -qxF -- "$GAME"; then
    echo "Game '$GAME' not found" >&2
    exit 1
fi

CURRENT=""
while IFS=$'\x1f' read -r gname label origin link type; do
    [ -n "$gname" ] || continue
    if [ -n "$GAME" ] && [ "$gname" != "$GAME" ]; then
        continue
    fi
    if [ "$gname" != "$CURRENT" ]; then
        printf '%s%s%s\n' "$MAGENTA" "$gname" "$RESET"
        CURRENT="$gname"
    fi
    if [ -z "$link" ]; then
        status "$YELLOW" "$label" "NO LINUX LINK"
        continue
    fi
    if [ -z "$origin" ]; then
        status "$RED" "$label" "FAILED(bad entry)"
        continue
    fi
    new_symlink "$link" "$origin" "$label" "$type"
done < <(json_get entries)
