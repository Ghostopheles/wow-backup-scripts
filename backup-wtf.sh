#!/usr/bin/env bash
# Backs up World of Warcraft WTF folders to timestamped zip archives.
# Runs on Windows (Git Bash / MSYS2 / Cygwin), macOS, and Linux (Wine / Proton installs).

usage() {
    cat <<'EOF'
Usage: backup-wtf.sh [options]

  -i, --install-path PATH   WoW root folder (contains _retail_, ...). Auto-detected when omitted.
  -d, --destination PATH    Folder to write backups to. Prompted for when omitted.
  -f, --flavors LIST        Comma-separated flavors, e.g. retail,classic_era. Prompted for when omitted.
  -a, --all                 Back up every flavor without prompting.
  -h, --help                Show this help.
EOF
}

set -o pipefail

if [ -t 1 ]; then
    C_STEP=$'\033[36m'; C_WARN=$'\033[33m'; C_OFF=$'\033[0m'
else
    C_STEP=; C_WARN=; C_OFF=
fi
step() { printf '%s==> %s%s\n' "$C_STEP" "$*" "$C_OFF"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '%s    ! %s%s\n' "$C_WARN" "$*" "$C_OFF" >&2; }
die() { warn "$*"; exit 1; }

# Under `curl | bash` stdin is the script itself, so prompts must read from the terminal.
PROMPT_IN=/dev/stdin
if [ ! -t 0 ] && { : < /dev/tty; } 2>/dev/null; then PROMPT_IN=/dev/tty; fi
ask() { read -r -p "$1" "$2" < "$PROMPT_IN"; }

case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*) PLATFORM=windows ;;
    Darwin) PLATFORM=mac ;;
    *) PLATFORM=linux ;;
esac

# Stops MSYS from rewriting Windows-style switches (reg /v, tasklist /FI) into paths.
export MSYS2_ARG_CONV_EXCL='*'

# Other toolchains on PATH (e.g. Anaconda) can ship a cygpath that emits /cygdrive paths; use the shell's own.
CYGPATH=/usr/bin/cygpath
[ -x "$CYGPATH" ] || CYGPATH=cygpath

to_posix() {
    if [ "$PLATFORM" = windows ] && command -v "$CYGPATH" >/dev/null 2>&1; then
        "$CYGPATH" -u "$1"
    else
        printf '%s\n' "$1"
    fi
}

list_flavors() {
    local dir
    for dir in "$1"/_*_/; do
        [ -d "${dir}WTF" ] && basename "$dir"
    done
}

# Sets ROOT when PATH (or its parent, if PATH is a flavor folder) is a WoW install.
try_root() {
    local p="$1"
    [ -n "$p" ] || return 1
    p="${p%\"}"; p="${p#\"}"
    case "$p" in "~"*) p="$HOME${p#\~}" ;; esac
    p="$(to_posix "$p")"
    while [ "$p" != / ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
    [ -d "$p" ] || return 1
    case "$(basename "$p")" in _*_) p="$(dirname "$p")" ;; esac
    [ -n "$(list_flavors "$p")" ] || return 1
    ROOT="$(cd "$p" && pwd)"
}

find_from_known_locations() {
    case "$PLATFORM" in
        windows)
            local entry name value
            for entry in \
                'HKLM\SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft|InstallPath' \
                'HKLM\SOFTWARE\Blizzard Entertainment\World of Warcraft|InstallPath' \
                'HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\World of Warcraft|InstallLocation'; do
                name="${entry#*|}"
                value="$(reg.exe query "${entry%|*}" /v "$name" 2>/dev/null | tr -d '\r' | sed -n "s/^ *$name *REG_[A-Z_]* *//p")"
                try_root "$value" && return 0
            done
            ;;
        mac)
            try_root '/Applications/World of Warcraft' && return 0
            ;;
        linux)
            local prefix
            for prefix in \
                "${WINEPREFIX:-$HOME/.wine}" \
                "$HOME"/Games/* \
                "$HOME"/.local/share/bottles/bottles/* \
                "$HOME"/.var/app/com.usebottles.bottles/data/bottles/bottles/* \
                "$HOME"/.steam/steam/steamapps/compatdata/*/pfx \
                "$HOME"/.local/share/Steam/steamapps/compatdata/*/pfx; do
                try_root "$prefix/drive_c/Program Files (x86)/World of Warcraft" && return 0
            done
            ;;
    esac
    return 1
}

# Prints "<pid> <port>" for every TCP port the Battle.net Agent is listening on.
agent_ports() {
    local pid pids
    case "$PLATFORM" in
        windows)
            pids="$(tasklist.exe /FI 'IMAGENAME eq Agent.exe' /FO CSV /NH 2>/dev/null | tr -d '\r' | awk -F'","' 'NF > 1 { print $2 }')"
            [ -n "$pids" ] || return
            # A zero remote endpoint marks a listening socket without relying on the localized state column.
            netstat.exe -ano -p TCP 2>/dev/null | tr -d '\r' | awk -v pids=" $(echo $pids) " '
                $1 == "TCP" && ($3 == "0.0.0.0:0" || $3 == "[::]:0") && index(pids, " " $5 " ") {
                    n = split($2, a, ":"); print $5, a[n]
                }'
            ;;
        mac)
            for pid in $(pgrep -x Agent 2>/dev/null); do
                ps -o command= -p "$pid" | grep -q 'Battle\.net' || continue
                lsof -nP -a -p "$pid" -iTCP -sTCP:LISTEN -Fn 2>/dev/null | sed -n "s/^n.*:\([0-9][0-9]*\)\$/$pid \1/p"
            done
            ;;
        linux)
            command -v ss >/dev/null 2>&1 || return
            for pid in $(pgrep -f 'Agent\.exe' 2>/dev/null); do
                ss -ltnp 2>/dev/null | grep "pid=$pid," | awk -v pid="$pid" '{ n = split($4, a, ":"); print pid, a[n] }'
            done
            ;;
    esac
}

agent_get() {
    local args=(-s --max-time 5 --noproxy '*' -A 'phoenix-agent/1.0')
    [ -n "$3" ] && args+=(-H "Authorization: $3")
    curl "${args[@]}" "http://127.0.0.1:$1/$2" | tr -d '\r\n'
}

# Prints the string value of KEY from the JSON on stdin.
json_str() {
    sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -n 1 | sed 's#\\/#/#g; s#\\\\#\\#g'
}

# Under Wine the Agent reports Windows paths; map them into the Agent's Wine prefix.
agent_path_to_posix() {
    local pid="$1" p="$2" prefix drive
    if [ "$PLATFORM" = linux ] && [[ "$p" =~ ^[A-Za-z]: ]]; then
        prefix="$(tr '\0' '\n' < "/proc/$pid/environ" 2>/dev/null | sed -n 's/^WINEPREFIX=//p')"
        drive="$(printf '%s' "${p:0:1}" | tr '[:upper:]' '[:lower:]')"
        p="${prefix:-$HOME/.wine}/dosdevices/$drive:$(printf '%s' "${p:2}" | tr '\\' '/')"
    fi
    printf '%s\n' "$p"
}

find_from_agent() {
    command -v curl >/dev/null 2>&1 || { warn 'curl not found, skipping Battle.net Agent lookup.'; return 1; }
    local ports pid port token uids uid dir
    ports="$(agent_ports | sort -u)"
    [ -n "$ports" ] || { warn 'Battle.net Agent is not running or has no listening ports.'; return 1; }

    while read -r pid port; do
        token="$(agent_get "$port" agent | json_str authorization)"
        [ -n "$token" ] || continue
        info "Connected to Battle.net Agent on port $port."

        # Retail's product id is wow_<locale> (e.g. wow_enus).
        uids="$(agent_get "$port" game "$token" | grep -oE 'wow_[a-z]+' | grep -E '^wow_[a-z]{4}$' | grep -vx wow_beta | sort -u)"
        [ -n "$uids" ] || { warn 'No retail WoW product found in Agent game list.'; continue; }

        for uid in $uids; do
            dir="$(agent_get "$port" "game/$uid" "$token" | json_str install_dir)"
            [ -n "$dir" ] || continue
            if try_root "$(agent_path_to_posix "$pid" "$dir")"; then
                info "Product $uid installed at $dir"
                return 0
            fi
        done
    done <<EOF
$ports
EOF
    return 1
}

read_root() {
    local answer
    while true; do
        ask '    Enter WoW install folder (contains _retail_ etc.), or blank to quit: ' answer || return 1
        [ -n "$answer" ] || return 1
        try_root "$answer" && return 0
        warn 'No flavor folders with a WTF folder found there.'
    done
}

resolve_flavor() {
    local t f
    t="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
    if [[ "$t" =~ ^[0-9]+$ ]]; then
        t=$((10#$t))
        [ "$t" -ge 1 ] && [ "$t" -le "${#AVAILABLE[@]}" ] || return 1
        printf '%s\n' "${AVAILABLE[$((t - 1))]}"
        return 0
    fi
    t="${t#_}"; t="${t%_}"
    for f in "${AVAILABLE[@]}"; do
        [ "$f" = "_${t}_" ] && { printf '%s\n' "$f"; return 0; }
    done
    return 1
}

# Fills SELECTED from a comma/space separated list; unknown tokens are collected in BAD.
parse_flavors() {
    local token match f seen
    SELECTED=(); BAD=
    for token in $(printf '%s' "$1" | tr ',' ' '); do
        if ! match="$(resolve_flavor "$token")"; then
            BAD="$BAD $token"
            continue
        fi
        seen=0
        for f in "${SELECTED[@]}"; do [ "$f" = "$match" ] && seen=1; done
        [ "$seen" -eq 1 ] || SELECTED+=("$match")
    done
    [ -z "$BAD" ]
}

wow_running() {
    case "$PLATFORM" in
        windows) tasklist.exe /FO CSV /NH 2>/dev/null | grep -qiE '^"Wow(Classic)?[TB]?\.exe"' ;;
        mac) pgrep -f 'World of Warcraft.*\.app/Contents/MacOS' >/dev/null 2>&1 ;;
        linux) pgrep -f 'Wow(Classic)?[TB]?\.exe' >/dev/null 2>&1 ;;
    esac
}

pick_zipper() {
    local wintar
    if command -v zip >/dev/null 2>&1; then
        ZIPPER=zip
    elif [ "$PLATFORM" = windows ] && wintar="$(to_posix "${SYSTEMROOT:-C:\\Windows}")/System32/tar.exe" && [ -x "$wintar" ]; then
        ZIPPER=wintar; WINTAR="$wintar"
    elif tar --version 2>/dev/null | grep -qi bsdtar; then
        ZIPPER=bsdtar
    elif command -v python3 >/dev/null 2>&1; then
        ZIPPER=python3
    else
        die 'No zip tool found (need zip, bsdtar, or python3).'
    fi
}

# Zips PARENT/WTF into OUT, keeping WTF as the top-level folder.
make_zip() {
    local parent="$1" out="$2"
    case "$ZIPPER" in
        zip) (cd "$parent" && zip -qr "$out" WTF) ;;
        wintar) "$WINTAR" --format zip -cf "$("$CYGPATH" -w "$out")" -C "$("$CYGPATH" -w "$parent")" WTF ;;
        bsdtar) tar --format zip -cf "$out" -C "$parent" WTF ;;
        python3) python3 -c 'import sys, shutil; shutil.make_archive(sys.argv[1], "zip", sys.argv[2], "WTF")' "${out%.zip}" "$parent" ;;
    esac
}

human_size() {
    awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.2f GB", k / 1048576; else if (k >= 1024) printf "%.1f MB", k / 1024; else printf "%d KB", k }'
}

main() {
    INSTALL_PATH=
    DESTINATION=
    FLAVORS=
    ALL=0
    while [ $# -gt 0 ]; do
        case "$1" in
            -i|--install-path|-d|--destination|-f|--flavors)
                [ $# -ge 2 ] || die "$1 needs a value."
                case "$1" in
                    -i|--install-path) INSTALL_PATH="$2" ;;
                    -d|--destination) DESTINATION="$2" ;;
                    *) FLAVORS="$2" ;;
                esac
                shift 2
                ;;
            -a|--all) ALL=1; shift ;;
            -h|--help) usage; exit 0 ;;
            *) usage >&2; die "Unknown option: $1" ;;
        esac
    done

    step 'Locating World of Warcraft'
    ROOT=
    if [ -n "$INSTALL_PATH" ]; then
        try_root "$INSTALL_PATH" || die "'$INSTALL_PATH' is not a WoW install folder."
    fi
    if [ -z "$ROOT" ]; then
        if [ "$PLATFORM" = windows ]; then info 'Checking registry...'; else info 'Checking default install locations...'; fi
        find_from_known_locations
    fi
    if [ -z "$ROOT" ]; then
        info 'Not found, asking Battle.net Agent...'
        find_from_agent
    fi
    if [ -z "$ROOT" ]; then
        warn 'Could not detect the install automatically.'
        read_root || die 'No install folder given. Nothing backed up.'
    fi
    info "Install: $ROOT"

    AVAILABLE=()
    while IFS= read -r f; do
        [ -n "$f" ] && AVAILABLE+=("$f")
    done < <(list_flavors "$ROOT")

    step "Found ${#AVAILABLE[@]} flavor(s) with a WTF folder"
    if [ "$ALL" -eq 1 ]; then
        SELECTED=("${AVAILABLE[@]}")
    elif [ -n "$FLAVORS" ]; then
        parse_flavors "$FLAVORS" || die "Unknown flavor(s):$BAD. Available: ${AVAILABLE[*]}"
    else
        i=1
        for f in "${AVAILABLE[@]}"; do
            info "[$i] $f"
            i=$((i + 1))
        done
        while true; do
            ask '    Flavors to back up (blank = all, or e.g. 1,3 or retail,classic): ' answer || die 'No flavors selected.'
            if [ -z "$answer" ]; then
                SELECTED=("${AVAILABLE[@]}")
                break
            fi
            parse_flavors "$answer" && break
            warn "Unknown flavor(s):$BAD"
        done
    fi
    info "Selected: ${SELECTED[*]}"

    if [ -z "$DESTINATION" ]; then
        default_dest="$HOME/Documents/WoW WTF Backups"
        ask "    Backup destination folder (blank = $default_dest): " DESTINATION
        DESTINATION="${DESTINATION:-$default_dest}"
    fi
    DESTINATION="${DESTINATION%\"}"; DESTINATION="${DESTINATION#\"}"
    case "$DESTINATION" in "~"*) DESTINATION="$HOME${DESTINATION#\~}" ;; esac
    DESTINATION="$(to_posix "$DESTINATION")"
    mkdir -p "$DESTINATION" || die "Cannot create $DESTINATION"
    DESTINATION="$(cd "$DESTINATION" && pwd)"

    if wow_running; then
        warn 'WoW is running. SavedVariables are only written on logout or /reload, so recent changes may be missing.'
    fi

    pick_zipper
    stamp="$(date +%Y-%m-%d_%H%M%S)"
    failed=0

    step "Backing up to $DESTINATION"
    for flavor in "${SELECTED[@]}"; do
        src="$ROOT/$flavor"
        name="${flavor#_}"; name="${name%_}"
        out="$DESTINATION/${name}_WTF_$stamp.zip"
        files="$(find "$src/WTF" -type f | wc -l | tr -d ' ')"
        size_kb="$(du -sk "$src/WTF" | cut -f1)"

        info "$flavor: $files files, $(human_size "$size_kb")..."
        start="$(date +%s)"
        if make_zip "$src" "$out" && [ -s "$out" ]; then
            zip_kb=$(( $(wc -c < "$out") / 1024 ))
            info "  -> $(basename "$out") ($(human_size "$zip_kb"), $(( $(date +%s) - start ))s)"
        else
            failed=$((failed + 1))
            warn "Failed to create $(basename "$out")"
            rm -f "$out"
        fi
    done

    if [ "$failed" -gt 0 ]; then
        step "Done with $failed failure(s)."
        exit 1
    fi
    step "Done. ${#SELECTED[@]} backup(s) written."
}

main "$@"
