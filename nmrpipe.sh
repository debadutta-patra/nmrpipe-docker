#!/bin/bash
# nmrpipe.sh: launcher for the NMRPipe/NMRDraw container on macOS and Linux.
# Works with macOS's built-in bash 3.2; uses OrbStack, Docker Desktop or Colima (Mac) or Docker Engine (Linux).
#
# Setup (once):
#   ./nmrpipe.sh setup [--install] check requirements (Docker/OrbStack, XQuartz...), optionally install them
#   ./nmrpipe.sh download          fetch the official NMRPipe files from NIST IBBR
#   ./nmrpipe.sh build             build the image (native arm64 on Apple Silicon)
#   ./nmrpipe.sh install-commands  make nmrPipe, bruk2pipe, nmrDraw... work in your terminal
#
# Daily use:
#   nmrPipe ..., showhdr ..., etc. any NMRPipe command, run in the current folder
#   nmr ./nmrproc.com              run a script (whole pipeline) inside the container
#   nmr -c 'cmd | cmd | cmd'       run a pipeline inside the container
#   nmr                            interactive C shell in the current folder
#   nmrDraw, bruker, varian        GUIs open as native windows (XQuartz), or in the browser desktop
#
# Other commands (also available as `nmrpipe-docker <command>` after install-commands):
#   start [DIR] | stop | restart   browser desktop on http://localhost:6080 (DIR: default current folder)
#   share [DIR] | unshare [DIR]    keep a folder outside home/external drives shared
#   open | status | logs | doctor  view, inspect and check
#   x11 [DIR]                      an NMRPipe terminal as a native (XQuartz) window
#   update [--check]               install a new NMRPipe release from IBBR (checked weekly automatically)
#   uninstall [--all]              remove everything this installed
#   uninstall-commands             remove only the terminal commands
#
# Shared computers (run once by an administrator, after building the image):
#   install-system                 commands for every user, in /usr/local/bin
#   uninstall-system               remove that again
#   export-image [FILE]            save the image so another user/computer can load it

set -e

# ---- Locate this script, following symlinks (no readlink -f on older macOS) ------
resolve_link() {
    local p="$1" t
    while [ -L "$p" ]; do
        t="$(readlink "$p")"
        case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
    done
    echo "$p"
}
INVOKED="$(basename "$0")"
SCRIPT="$(resolve_link "$0")"
HERE="$(cd "$(dirname "$SCRIPT")" && pwd)"
SCRIPT="$HERE/$(basename "$SCRIPT")"

CONF_DIR="${NMRPIPE_CONF_DIR:-$HOME/.nmrpipe-docker}"
BIN_DIR="$CONF_DIR/bin"
SYSTEM_CONF="/etc/nmrpipe-docker.conf"
SYSTEM_PREFIX_DEFAULT="/opt/nmrpipe-docker"
SYSTEM_BIN="/usr/local/bin"
# Precedence: environment > your ~/.nmrpipe-docker/config > system-wide /etc/nmrpipe-docker.conf
# (both files only fill in variables that are still unset).
# shellcheck disable=SC1090,SC1091
[ -f "$CONF_DIR/config" ] && . "$CONF_DIR/config"
# shellcheck disable=SC1090
[ -f "$SYSTEM_CONF" ] && . "$SYSTEM_CONF"

# ---- Settings (environment variables override these) -----------------------------
# Each user gets their own container, running as that user, on ports chosen automatically,
# so several people can use NMRPipe on the same computer at once.
USER_TAG="$(id -un 2>/dev/null | tr -c 'A-Za-z0-9_.\n-' '_')"
[ -n "$USER_TAG" ] || USER_TAG="uid$(id -u)"
IMAGE="${NMRPIPE_IMAGE:-nmrpipe:latest}"
IMAGE_ARCHIVE="${NMRPIPE_IMAGE_ARCHIVE:-}"   # shared image file, loaded automatically if needed
NAME="${NMRPIPE_CONTAINER:-nmrpipe-$USER_TAG}"
NOVNC_PORT="${NOVNC_PORT:-}"            # empty = pick a free port (see 'nmrpipe-docker status')
VNC_PORT="${VNC_PORT:-}"
VNC_PASSWORD="${VNC_PASSWORD:-nmrpipe}"
GEOMETRY="${GEOMETRY:-1680x1050}"
AUTOSTART_NMRDRAW="${AUTOSTART_NMRDRAW:-1}"
NMR_TYPE="${NMR_TYPE:-auto}"
DL_BASE="${NMRPIPE_DL_BASE:-https://www.ibbr.umd.edu/api/nmrpipe/download?fileName=}"

default_mounts() {
    if [ "$(uname -s)" = Darwin ]; then echo "$HOME:/Volumes"     # home + external/network drives
    else echo "$HOME:/mnt:/media"; fi                             # home + mounted disks
}
# Host folders shared with the long-running container at the SAME path, so paths work
# unchanged. Folders you use outside these are remembered in $CONF_DIR/folders and added
# the next time the container starts; until then commands there run in a one-off container.
NMRPIPE_MOUNTS="${NMRPIPE_MOUNTS:-$(default_mounts)}"
FOLDERS_FILE="$CONF_DIR/folders"

# Where GUI programs open: auto = native windows (XQuartz on macOS, the desktop's X server
# on Linux) when available, otherwise the browser desktop; or force x11 / browser.
NMRPIPE_DISPLAY="${NMRPIPE_DISPLAY:-auto}"
GUI_DETACHED=" nmrDraw "                       # returns immediately, like `nmrDraw &`
GUI_FOREGROUND=" nmrWish bruker varian jeol ${NMRPIPE_GUI_COMMANDS:-} "  # waits until closed

FILES_DIR="$HERE/nmrpipe_files"
REQUIRED_FILES="install.com binval.com NMRPipeX.tZ s.tZ"
DEFAULT_FILES="dyn.tZ"
EXTRA_FILES="talos_nmrPipe.tZ plugin.smile.tZ"

say()  { printf '\033[1;34m==>\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[1;33mWarning:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }

# ---- Helpers -----------------------------------------------------------------------
detect_platform() {
    if [ -n "$PLATFORM" ]; then echo "$PLATFORM"; return; fi
    # hw.optional.arm64 is 1 on Apple Silicon even when this shell runs under Rosetta.
    if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = "1" ]; then
        echo linux/arm64
    else
        case "$(uname -m)" in arm64|aarch64) echo linux/arm64 ;; *) echo linux/amd64 ;; esac
    fi
}
PLATFORM="$(detect_platform)"

# ---- Container engine: OrbStack, Docker Desktop, Colima (macOS) or Docker Engine (Linux) ----
# NMRPIPE_ENGINE = auto | orbstack | docker-desktop | colima | docker
NMRPIPE_ENGINE="${NMRPIPE_ENGINE:-auto}"
NMRPIPE_START_ENGINE="${NMRPIPE_START_ENGINE:-1}"   # start the engine automatically when it isn't running

# Docker CLI locations the engines use, in case they aren't on PATH (e.g. in a fresh shell).
if [ "$(uname -s)" = Darwin ]; then
    for _d in "$HOME/.orbstack/bin" /Applications/Docker.app/Contents/Resources/bin "$HOME/Applications/Docker.app/Contents/Resources/bin" /opt/homebrew/bin /usr/local/bin; do
        case ":$PATH:" in *":$_d:"*) ;; *) [ -d "$_d" ] && PATH="$PATH:$_d" ;; esac
    done
    unset _d
fi

engine_context() {   # Docker context name for an engine
    case "$1" in
        orbstack) echo orbstack ;; docker-desktop) echo desktop-linux ;; colima) echo colima ;; *) echo "" ;;
    esac
}

# Pin the launcher to the chosen engine, whatever the global `docker context` says,
# unless the user already directs Docker somewhere explicitly.
if [ "$NMRPIPE_ENGINE" != auto ] && [ -z "${DOCKER_HOST:-}" ] && [ -z "${DOCKER_CONTEXT:-}" ]; then
    _ctx="$(engine_context "$NMRPIPE_ENGINE")"
    [ -n "$_ctx" ] && export DOCKER_CONTEXT="$_ctx"
    unset _ctx
fi

mac_app() {   # mac_app NAME: path of NAME.app in /Applications, /Applications/Utilities or ~/Applications
    local d
    for d in /Applications /Applications/Utilities "$HOME/Applications"; do
        [ -d "$d/$1.app" ] && { echo "$d/$1.app"; return 0; }
    done
    return 1
}

engine_installed() {   # is this engine installed on this computer?
    case "$1" in
        orbstack)       mac_app OrbStack >/dev/null || command -v orb >/dev/null 2>&1 ;;
        docker-desktop) mac_app Docker >/dev/null ;;
        colima)         command -v colima >/dev/null 2>&1 ;;
        docker)         command -v dockerd >/dev/null 2>&1 || [ -S /var/run/docker.sock ] ;;
        *) return 1 ;;
    esac
}

detect_engine() {   # the engine in use (or the one that would be used)
    local ctx os e
    if [ "$NMRPIPE_ENGINE" != auto ]; then echo "$NMRPIPE_ENGINE"; return; fi
    [ "$(uname -s)" = Darwin ] || { echo docker; return; }
    ctx="${DOCKER_CONTEXT:-$(docker context show 2>/dev/null)}"
    case "$ctx" in
        orbstack) echo orbstack; return ;; desktop-linux) echo docker-desktop; return ;; colima*) echo colima; return ;;
    esac
    os="$(docker info --format '{{.OperatingSystem}}' 2>/dev/null)"
    case "$os" in *OrbStack*) echo orbstack; return ;; *"Docker Desktop"*) echo docker-desktop; return ;; esac
    for e in orbstack docker-desktop colima; do engine_installed "$e" && { echo "$e"; return; }; done
    echo none
}

engine_label() {
    case "$1" in
        orbstack) echo OrbStack ;; docker-desktop) echo "Docker Desktop" ;; colima) echo Colima ;;
        docker) echo "Docker Engine" ;; none) echo "no container engine" ;; *) echo "$1" ;;
    esac
}

start_engine() {   # try to start the engine; 0 once Docker answers
    local e="$1" i=0
    case "$e" in
        orbstack)       say "Starting OrbStack"; orb start >/dev/null 2>&1 || open -a OrbStack 2>/dev/null ;;
        docker-desktop) say "Starting Docker Desktop (this can take a minute)"; open -a Docker 2>/dev/null ;;
        colima)         say "Starting Colima"; colima start >&2 ;;
        *) return 1 ;;
    esac
    while [ $i -lt 90 ]; do
        docker info >/dev/null 2>&1 && return 0
        sleep 2; i=$((i+1))
    done
    return 1
}

need_docker() {
    local err e
    e="$(detect_engine)"
    if ! command -v docker >/dev/null 2>&1; then
        if [ "$(uname -s)" = Darwin ]; then
            die "The docker command was not found. Install OrbStack, Docker Desktop or Colima (see './nmrpipe.sh setup'), then open a new terminal."
        fi
        die "Docker is not installed. Run './nmrpipe.sh setup' for instructions (or 'setup --install')."
    fi
    err="$(docker info 2>&1 >/dev/null)" && return 0
    case "$err" in
        *ermission\ denied*)
            die "Your account isn't allowed to use Docker on this computer. Ask an administrator to give you access
       (on Linux: sudo usermod -aG docker $(id -un), then log out and back in; note that membership of the
       'docker' group amounts to administrator rights, so only grant it to trusted users)." ;;
    esac
    if [ "$(uname -s)" = Darwin ] && [ "$e" != none ] && ! engine_installed "$e"; then
        die "$(engine_label "$e") is not installed. Run './nmrpipe.sh setup' (or 'setup --install')."
    fi
    if [ "$(uname -s)" = Darwin ] && [ "$NMRPIPE_START_ENGINE" = 1 ] && engine_installed "$e"; then
        start_engine "$e" && return 0
        die "$(engine_label "$e") did not start. Open it from Applications, check for error messages, then retry."
    fi
    case "$e" in
        none)   die "No container engine is running. Install one with './nmrpipe.sh setup' (OrbStack, Docker Desktop or Colima)." ;;
        docker) die "Docker Engine is not running. Start it with: sudo systemctl start docker   (and 'sudo systemctl enable docker' to start it at boot)" ;;
        *)      die "$(engine_label "$e") is not running. Start it and retry." ;;
    esac
}

need_image() {
    docker image inspect "$IMAGE" >/dev/null 2>&1 && return 0
    if [ -n "$IMAGE_ARCHIVE" ] && [ -r "$IMAGE_ARCHIVE" ]; then
        say "Loading the shared NMRPipe image from $IMAGE_ARCHIVE (first use only, takes a minute)"
        docker load -i "$IMAGE_ARCHIVE" >/dev/null || die "Could not load $IMAGE_ARCHIVE."
        docker image inspect "$IMAGE" >/dev/null 2>&1 && return 0
    fi
    die "Image $IMAGE not found. Run: ./nmrpipe.sh download && ./nmrpipe.sh build"
}

run_as_args() {   # RUN_AS: run container processes as the calling user, with their groups
    local g gid
    gid="$(id -g)"
    RUN_AS=(--user "$(id -u):$gid" --label "nmrpipe.user=$USER_TAG" -e "NMR_UMASK=$(umask)")
    for g in $(id -G); do [ "$g" = "$gid" ] || RUN_AS+=(--group-add "$g"); done
}

container_port() {   # container_port INTERNAL_PORT: host port it is published on
    docker port "$NAME" "$1/tcp" 2>/dev/null | sed -n '1s/.*://p'
}

container_state() {   # running, paused, exited, created, restarting, dead, or empty if there is none
    docker inspect -f '{{.State.Status}}' "$NAME" 2>/dev/null || true
}

resume_if_paused() {   # a paused container still counts as "running" to Docker but can't run commands
    if [ "$(container_state)" = paused ]; then
        if docker unpause "$NAME" >/dev/null 2>&1; then
            say "The NMRPipe container was paused; resumed it."
        elif [ "$(container_state)" != running ]; then   # (not just resumed by a parallel pipeline stage)
            warn "The NMRPipe container is paused and could not be resumed; try: nmrpipe-docker restart"
        fi
    fi
}

is_running() {   # running and able to run commands (a paused container is resumed first)
    resume_if_paused
    [ "$(container_state)" = running ]
}

abs_dir() {
    mkdir -p "$1" 2>/dev/null || true
    [ -d "$1" ] || die "Folder '$1' does not exist and could not be created."
    (cd "$1" && pwd)
}

path_under() {   # path_under PATH ROOTS(colon-separated)
    local p="$1" r
    local IFS=':'
    for r in $2; do
        [ -n "$r" ] || continue
        case "$p/" in "${r%/}"/*) return 0 ;; esac
    done
    return 1
}

here_dir() { pwd -P; }   # physical path: symlinks resolved, as Docker mounts need

remembered_folders() {   # colon-separated list of remembered extra folders that still exist
    local f out=""
    [ -f "$FOLDERS_FILE" ] || return 0
    while IFS= read -r f; do
        [ -n "$f" ] && [ -d "$f" ] && out="${out:+$out:}$f"
    done < "$FOLDERS_FILE"
    echo "$out"
}

is_shareable() {   # false for folders that would hide the container's own system files
    case "$1" in
        /|/bin|/bin/*|/boot|/boot/*|/dev|/dev/*|/etc|/etc/*|/lib|/lib/*|/lib32*|/lib64*|/libx32*|\
        /opt|/proc|/proc/*|/run|/run/*|/sbin|/sbin/*|/sys|/sys/*|/usr|/usr/*|/var|/home|/tmp|/private) return 1 ;;
    esac
    return 0
}

check_shareable() {
    is_shareable "$1" || die "The folder $1 can't be shared with the container (it would hide the container's own system files). Put your spectra in a regular folder."
}

share_root_for() {   # the folder to share so that DIR and its neighbours (../other_expt) work
    local d="$1" mp top c
    mp="$(df -P "$d" 2>/dev/null | awk 'NR==2 {print $NF}')"   # the disk DIR is on, e.g. /data
    top="/$(echo "$d" | cut -d/ -f2)"                          # or its top-level folder, e.g. /srv
    for c in "$mp" "$top"; do
        if [ -n "$c" ] && [ "$c" != / ] && path_under "$d" "$c" && is_shareable "$c"; then
            echo "$c"; return
        fi
    done
    echo "$d"
}

remember_folder() {   # remember_folder DIR: add DIR (dropping entries inside it); 0 if newly added
    local d="$1" f tmp i=0 rc
    path_under "$d" "$(remembered_folders)" && return 1
    mkdir -p "$CONF_DIR"
    # Pipeline stages start together: take a simple lock so only one of them records the folder.
    while ! mkdir "$CONF_DIR/.lock" 2>/dev/null; do
        i=$((i+1)); [ $i -gt 50 ] && break; sleep 0.1
    done
    rc=0; _remember_locked "$d" || rc=$?
    rmdir "$CONF_DIR/.lock" 2>/dev/null || true
    return $rc
}

_remember_locked() {
    local d="$1" f tmp
    path_under "$d" "$(remembered_folders)" && return 1
    tmp="$(mktemp)"
    if [ -f "$FOLDERS_FILE" ]; then
        while IFS= read -r f; do
            [ -n "$f" ] && ! path_under "$f" "$d" && echo "$f"
        done < "$FOLDERS_FILE" > "$tmp"
    fi
    echo "$d" >> "$tmp"
    cat "$tmp" > "$FOLDERS_FILE"; rm -f "$tmp"
    return 0
}

container_mounts() {
    local m
    m="$(docker inspect -f '{{index .Config.Labels "nmrpipe.mounts"}}' "$NAME" 2>/dev/null || true)"
    [ "$m" = "<no value>" ] && m=""
    echo "$m"
}

browser_url() {
    local port="${NOVNC_PORT:-$(container_port 6080)}"
    echo "http://localhost:${port:-6080}/vnc.html?autoconnect=1&resize=scale&password=${VNC_PASSWORD}"
}

open_browser() {
    local url; url="$(browser_url)"
    if [ "$(uname -s)" = Darwin ]; then open "$url"
    elif command -v xdg-open >/dev/null 2>&1; then xdg-open "$url" >/dev/null 2>&1 &
    else echo "Open: $url" >&2
    fi
    mkdir -p "$CONF_DIR" 2>/dev/null && docker inspect -f '{{.Id}}' "$NAME" > "$CONF_DIR/.browser-opened" 2>/dev/null || true
}

# start_container DATA_DIR START_DIR AUTOSTART: starts the desktop container (detached).
start_container() {   # start_container START_DIR AUTOSTART_NMRDRAW
    local startdir="$1" autostart="$2" roots extra r label=""
    local mounts=()
    roots="$NMRPIPE_MOUNTS"
    extra="$(remembered_folders)"
    [ -n "$extra" ] && roots="$roots:$extra"
    if [ -n "$startdir" ] && ! path_under "$startdir" "$roots"; then roots="$roots:$(share_root_for "$startdir")"; fi
    local IFS=':'
    for r in $roots; do
        [ -d "$r" ] || continue
        path_under "$r" "$label" && continue          # already covered
        mounts+=(-v "$r:$r")
        label="${label:+$label:}$r"
    done
    unset IFS
    # Linux: give the container the desktop's X socket so GUI programs open native windows.
    x11_socket_args
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    run_as_args
    docker run -d --name "$NAME" --platform "$PLATFORM" "${RUN_AS[@]}" \
        -p "127.0.0.1:${NOVNC_PORT}:6080" -p "127.0.0.1:${VNC_PORT}:5900" \
        "${mounts[@]}" "${X11_SOCK[@]}" \
        --label "nmrpipe.mounts=$label" --label "nmrpipe.x11=$X11_LABEL" \
        -e VNC_PASSWORD="$VNC_PASSWORD" -e GEOMETRY="$GEOMETRY" \
        -e AUTOSTART_NMRDRAW="$autostart" -e START_DIR="${startdir:-$HOME}" \
        --shm-size=512m \
        "$IMAGE" desktop >/dev/null
    local i=0
    while [ $i -lt 120 ]; do
        docker exec "$NAME" true >/dev/null 2>&1 && return 0
        if ! is_running; then docker logs "$NAME" 2>&1 | tail -20 >&2; die "The container stopped while starting."; fi
        sleep 0.5; i=$((i+1))
    done
    die "The container did not become ready."
}

x11_socket_args() {   # Linux: sets X11_SOCK (docker args) and X11_LABEL for the desktop's X socket
    local n
    X11_SOCK=(); X11_LABEL=""
    [ "$(uname -s)" = Linux ] || return 0
    case "${DISPLAY:-}" in
        :*) n="${DISPLAY#:}"; n="${n%%.*}"
            if [ -S "/tmp/.X11-unix/X$n" ]; then
                X11_SOCK=(-v "/tmp/.X11-unix/X$n:/tmp/.X11-unix/X$n")
                X11_LABEL=":$n"
            fi ;;
    esac
}

start_container_once() {   # start the container unless another process (e.g. another pipeline stage) is doing so
    local lock="$CONF_DIR/.start.lock" i=0
    mkdir -p "$CONF_DIR"
    while ! mkdir "$lock" 2>/dev/null; do
        # Someone else is starting it: wait for them, then use their container.
        if [ $i -gt 600 ]; then rmdir "$lock" 2>/dev/null; i=0; continue; fi   # stale lock (> 2 min)
        sleep 0.2; i=$((i+1))
        if [ $((i % 5)) -eq 0 ] && is_running && docker exec "$NAME" true >/dev/null 2>&1; then return 1; fi
    done
    if is_running; then rmdir "$lock"; return 1; fi
    say "Starting the NMRPipe container (a few seconds; it keeps running until 'nmrpipe-docker stop')"
    start_container "$1" 0
    rmdir "$lock" 2>/dev/null || true
    return 0
}

mode_for() {   # how to attach a program: gui-detached, gui or tty
    case "$GUI_DETACHED" in *" $1 "*) echo gui-detached; return ;; esac
    case "$GUI_FOREGROUND" in *" $1 "*) echo gui; return ;; esac
    case "$1" in *.tcl) echo gui; return ;; esac     # nmrWish/Tk scripts
    echo tty
}

# ---- Native X11 windows (XQuartz on macOS, the desktop's X server on Linux) ------------
# On success these set X_ENV (extra `docker exec` arguments); on failure X_REASON says why.
xtool() {   # run an X utility from XQuartz or the PATH
    local t="$1"; shift
    if [ -x "/opt/X11/bin/$t" ]; then "/opt/X11/bin/$t" "$@"
    elif command -v "$t" >/dev/null 2>&1; then "$t" "$@"
    else return 127; fi
}

setup_xquartz() {
    local app i
    app="$(mac_app XQuartz)" || app=""
    if [ -z "$app" ]; then X_REASON="XQuartz is not installed; get it from https://www.xquartz.org for native windows"; return 1; fi
    if [ "$(defaults read org.xquartz.X11 nolisten_tcp 2>/dev/null)" != "0" ]; then
        # Accept connections from Docker, plus the window settings IBBR recommends for nmrDraw.
        defaults write org.xquartz.X11 nolisten_tcp -bool false
        defaults write org.xquartz.X11 wm_ffm -bool true
        defaults write org.xquartz.X11 wm_click_through -bool true
        defaults write org.xquartz.X11 wm_focus_on_new_window -bool true
        if pgrep -qf 'XQuartz.app|Xquartz|X11.bin'; then
            X_REASON="XQuartz was just configured for Docker; quit XQuartz once (Cmd-Q) and run the command again"
            return 1
        fi
    fi
    if ! nc -z localhost 6000 >/dev/null 2>&1; then
        say "Starting XQuartz"
        open -a "$app"
        i=0
        while [ $i -lt 30 ] && ! nc -z localhost 6000 >/dev/null 2>&1; do sleep 0.5; i=$((i+1)); done
        if ! nc -z localhost 6000 >/dev/null 2>&1; then
            X_REASON="XQuartz is not accepting connections (XQuartz > Settings > Security > 'Allow connections from network clients')"
            return 1
        fi
    fi
    X_HOST_DISPLAY=":0"
    X_DISPLAY="${XQ_HOST:-host.docker.internal}:0"   # refined in setup_native_display
}

setup_linux_x() {   # $1 = display the running container can reach (its nmrpipe.x11 label)
    local n
    case "${DISPLAY:-}" in
        "") X_REASON="no DISPLAY is set (no desktop session)"; return 1 ;;
        :*) ;;
        *)  X_REASON="DISPLAY=$DISPLAY is not a local display (e.g. ssh -X)"; return 1 ;;
    esac
    n="${DISPLAY#:}"; n=":${n%%.*}"
    if [ "$1" != "$n" ]; then
        X_REASON="the container was started without access to display $DISPLAY; run 'nmrpipe-docker restart'"
        return 1
    fi
    X_HOST_DISPLAY="$DISPLAY"
    X_DISPLAY="$n"
}

prepare_xauth() {   # $1 = folders shared with the container
    local f="$CONF_DIR/xauth" tmp
    X_ENV=(-e "DISPLAY=$X_DISPLAY")
    mkdir -p "$CONF_DIR"
    # Preferred: give the container the X server's access cookie, as a wildcard entry so it
    # matches whatever host name the container connects from.
    if path_under "$CONF_DIR" "$1"; then
        tmp="$f.$$"
        if xtool xauth nlist "$X_HOST_DISPLAY" 2>/dev/null | sed -e 's/^..../ffff/' > "$tmp.list" && [ -s "$tmp.list" ]; then
            rm -f "$tmp"
            xtool xauth -f "$tmp" nmerge "$tmp.list" >/dev/null 2>&1
            rm -f "$tmp.list"
            if [ -s "$tmp" ]; then
                chmod 644 "$tmp"; mv -f "$tmp" "$f"
                X_ENV+=(-e "XAUTHORITY=$f")
                return 0
            fi
        fi
        rm -f "$tmp" "$tmp.list"
    fi
    # Fallback when the server has no cookie: allow local connections only.
    if [ "$(uname -s)" = Darwin ]; then
        (export DISPLAY="$X_HOST_DISPLAY"; xtool xhost +localhost) >/dev/null 2>&1 || true
    else
        (export DISPLAY="$X_HOST_DISPLAY"; xtool xhost +local:) >/dev/null 2>&1 || true
    fi
}

ensure_native_fonts() {   # nmrDraw's Lucida/Open Look fonts must be known to the host X server
    local root="$CONF_DIR/fonts" d i=0 fp
    if [ ! -f "$root/.done" ]; then
        rm -rf "$root"; mkdir -p "$root"
        for d in $(docker exec "$NAME" cat /opt/nmrpipe/.fontdirs 2>/dev/null); do
            mkdir -p "$root/$i"
            docker exec "$NAME" tar -C "$d" -cf - . | tar -C "$root/$i" -xf -
            i=$((i+1))
        done
        touch "$root/.done"
    fi
    fp="$(export DISPLAY="$X_HOST_DISPLAY"; xtool xset q 2>/dev/null)" || return 0
    case "$fp" in *"$root"*) return 0 ;; esac
    for d in "$root"/*/; do
        [ -f "${d}fonts.dir" ] || continue
        (export DISPLAY="$X_HOST_DISPLAY"; xtool xset +fp "$d") >/dev/null 2>&1 || true
    done
    (export DISPLAY="$X_HOST_DISPLAY"; xtool xset fp rehash) >/dev/null 2>&1 || true
}

setup_native_display() {   # $1 = container's x11 label, $2 = shared folders
    X_REASON=""; X_ENV=()
    rm -f "$CONF_DIR/x11.env"
    case "$(uname -s)" in
        Darwin) setup_xquartz || return 1 ;;
        Linux)  setup_linux_x "$1" || return 1 ;;
        *)      X_REASON="native windows are not supported on this system"; return 1 ;;
    esac
    prepare_xauth "$2"
    if [ "$(uname -s)" = Darwin ] && ! docker exec "${X_ENV[@]}" "$NAME" xdpyinfo >/dev/null 2>&1; then
        # How the VM reaches the Mac differs between engines; try the usual names.
        local h
        for h in ${XQ_HOST:-host.docker.internal host.lima.internal host.orb.internal}; do
            X_DISPLAY="$h:0"; X_ENV[1]="DISPLAY=$X_DISPLAY"
            docker exec "${X_ENV[@]}" "$NAME" xdpyinfo >/dev/null 2>&1 && break
        done
    fi
    if ! docker exec "${X_ENV[@]}" "$NAME" xdpyinfo >/dev/null 2>&1; then
        X_REASON="the container could not connect to the X server ($X_DISPLAY)"
        [ "$(uname -s)" = Linux ] && X_REASON="$X_REASON; if your desktop session restarted, run 'nmrpipe-docker restart'"
        X_ENV=()
        return 1
    fi
    ensure_native_fonts
    printf '%s\n' "${X_ENV[@]}" > "$CONF_DIR/x11.env"   # reused by other commands
}

# exec_in_container MODE PROGRAM ARGS...: runs a program in the container, in the current
# folder. Uses the long-running container when the folder is shared with it (fast), and a
# one-off container with the folder attached otherwise.
exec_in_container() {
    local mode="$1"; shift
    local info cid mounts x11label just_started=0 line here target=exec
    here="$(here_dir)"
    local fmt='{{.State.Status}}|{{.Id}}|{{index .Config.Labels "nmrpipe.x11"}}|{{index .Config.Labels "nmrpipe.mounts"}}'
    command -v docker >/dev/null 2>&1 || die "Docker not found."
    info="$(docker inspect -f "$fmt" "$NAME" 2>/dev/null || true)"
    if [ "${info%%|*}" = paused ]; then
        resume_if_paused
        info="$(docker inspect -f "$fmt" "$NAME" 2>/dev/null || true)"
    fi
    if [ "${info%%|*}" != running ]; then
        need_docker; need_image
        check_shareable "$here"
        path_under "$here" "$NMRPIPE_MOUNTS:$(remembered_folders)" || remember_folder "$(share_root_for "$here")" || true
        start_container_once "$here" && just_started=1
        info="$(docker inspect -f "$fmt" "$NAME")"
    fi
    info="${info#*|}"
    cid="${info%%|*}"; info="${info#*|}"
    x11label="${info%%|*}"; mounts="${info#*|}"
    [ "$x11label" = "<no value>" ] && x11label=""
    [ "$mounts" = "<no value>" ] && mounts=""
    local share=""
    if ! path_under "$here" "$mounts"; then
        check_shareable "$here"
        target=oneoff
        share="$(share_root_for "$here")"
        if remember_folder "$share"; then
            say "Note: $share isn't shared with the running NMRPipe container yet, so commands there run"
            say "in a separate one-off container (a second or so slower). It's now remembered and will be"
            say "shared directly from the next 'nmrpipe-docker restart'."
        fi
    fi

    local flags=() run_cmd=("$@")
    X_ENV=()
    case "$mode" in
        gui*)
            if [ "$NMRPIPE_DISPLAY" != browser ] && setup_native_display "$x11label" "$mounts"; then
                :   # native window
            elif [ "$NMRPIPE_DISPLAY" = x11 ]; then
                die "Cannot open a native window: $X_REASON"
            elif [ $target = oneoff ]; then
                die "$1 would open in the browser desktop${X_REASON:+ ($X_REASON)}, but this folder isn't shared with it yet. Run 'nmrpipe-docker restart' here first."
            else
                X_ENV=()
                [ -n "$X_REASON" ] && say "Using the browser desktop: $X_REASON."
                if [ $just_started -eq 1 ] || [ "$(cat "$CONF_DIR/.browser-opened" 2>/dev/null)" != "$cid" ]; then
                    open_browser
                else
                    say "$1 opens in the NMRPipe desktop: $(browser_url)"
                fi
            fi
            if [ "$mode" = gui-detached ]; then
                flags=(-d)
                # Keep the output of detached programs for troubleshooting: nmr cat /tmp/nmrpipe-gui.log
                run_cmd=(bash -c 'exec "$0" "$@" >>/tmp/nmrpipe-gui.log 2>&1' "$@")
            fi ;;                                 # foreground GUIs get no stdin, so `&` works
        *)
            if [ -t 0 ] && [ -t 1 ]; then flags=(-it)
            elif [ -t 0 ]; then :                 # output redirected: leave the keyboard alone
            else flags=(-i)                       # data piped in
            fi
            # Programs not on the GUI list can still open windows on the last native display used.
            if [ "$NMRPIPE_DISPLAY" != browser ] && [ -f "$CONF_DIR/x11.env" ]; then
                while IFS= read -r line; do X_ENV+=("$line"); done < "$CONF_DIR/x11.env"
            fi ;;
    esac
    if [ $target = exec ]; then
        exec docker exec "${flags[@]}" "${X_ENV[@]}" -w "$here" -e "TERM=${TERM:-xterm}" -e "NMR_UMASK=$(umask)" "$NAME" /usr/local/bin/nmr-exec "${run_cmd[@]}"
    fi

    # One-off container: the usual shared folders plus this one, same paths as on the host.
    local roots r vols=() status=0
    roots="$mounts:$share"
    local IFS=':'
    for r in $roots; do [ -n "$r" ] && [ -d "$r" ] && vols+=(-v "$r:$r"); done
    unset IFS
    x11_socket_args
    if [ "$mode" = gui-detached ]; then flags=(--rm -d); else flags=(--rm "${flags[@]}"); fi
    run_as_args
    local run=(docker run "${flags[@]}" --platform "$PLATFORM" "${RUN_AS[@]}" "${vols[@]}" "${X11_SOCK[@]}" "${X_ENV[@]}"
               -w "$here" -e "TERM=${TERM:-xterm}" --shm-size=512m --label nmrpipe.oneoff=1
               --entrypoint /usr/local/bin/nmr-exec "$IMAGE" "${run_cmd[@]}")
    if [ "$mode" = gui-detached ]; then
        "${run[@]}" >/dev/null || status=$?               # don't print the container ID
    else
        "${run[@]}" || status=$?
    fi
    if [ $status -eq 125 ]; then
        warn "Docker could not attach $here. With Docker Desktop on a Mac, folders outside /Users, /Volumes, /private and /tmp must be added under Settings > Resources > File sharing."
    fi
    exit $status
}

nmr_main() {
    case "${1:-}" in
        "")           maybe_check_updates; exec_in_container tty tcsh -l ;;
        -c)           shift; [ $# -gt 0 ] || die "Usage: nmr -c 'pipeline'"
                      exec_in_container tty tcsh -f -c "$*" ;;
        -h|--help)    sed -n '/^# Daily use:/,/^#   nmrDraw/p' "$SCRIPT" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *)            exec_in_container "$(mode_for "$(basename "$1")")" "$@" ;;
    esac
}

file_size()  { wc -c < "$1" | tr -d ' '; }
file_magic() { head -c 2 "$1" | od -An -tx1 | tr -d ' \n'; }

is_html() { head -c 1024 "$1" | grep -qi '<html\|<!doctype\|<head'; }

archive_ok() {   # reads the whole archive; works for gzip, Unix compress (.Z) and plain tar
    case "$(file_magic "$1")" in
        1f8b|1f9d) gzip -dc "$1" 2>/dev/null | tar -tf - >/dev/null 2>&1 ;;   # gzip reads both
        *)         tar -tf "$1" >/dev/null 2>&1 ;;
    esac
}

describe_file() {   # size, checksum and detected format, for comparing with the IBBR page
    local fmt
    case "$(file_magic "$1")" in
        1f8b) fmt="gzip" ;; 1f9d) fmt="Unix compress (.Z)" ;; *) fmt="$(file -b "$1" 2>/dev/null | cut -d, -f1)" ;;
    esac
    echo "size $(file_size "$1") bytes, cksum $(cksum < "$1" | awk '{print $1}'), format: ${fmt:-unknown}"
}

verified() {   # verified <path>: true if this exact file was checked before (marker holds its size)
    [ -s "$1" ] && [ -f "$1.verified" ] && [ "$(cat "$1.verified")" = "$(file_size "$1")" ]
}

verify_file() {   # verify_file <path>: 0 = good, 1 = error page, 2 = archive unreadable
    local f="$1"
    [ -s "$f" ] || return 2
    if is_html "$f"; then return 1; fi
    case "$f" in
        *.tZ) archive_ok "$f" || return 2 ;;
    esac
    file_size "$f" > "$f.verified"
    return 0
}

fetch_with_resume() {   # fetch_with_resume NAME PARTFILE: up to 5 attempts, each resuming the last
    local f="$1" part="$2" attempt=1 rc
    while :; do
        if [ -s "$part" ]; then say "Resuming $f ($(file_size "$part") bytes so far)"; else say "Downloading $f"; fi
        rc=0
        curl -fL --connect-timeout 30 --speed-limit 1024 --speed-time 120 -C - --progress-bar \
             -o "$part" "${DL_BASE}${f}" || rc=$?
        case $rc in
            0)  return 0 ;;
            33|36) warn "The server can't resume this download; starting $f over."
                rm -f "$part" ;;                                   # no byte ranges
            22) [ -s "$part" ] || return $rc                       # HTTP error with nothing to resume
                warn "The server refused to resume; starting $f over."
                rm -f "$part" ;;
        esac
        [ $attempt -ge 5 ] && return $rc
        attempt=$((attempt+1))
        warn "Connection problem (curl error $rc); retrying in 10 s (attempt $attempt of 5)."
        sleep 10
    done
}

# ---- Commands --------------------------------------------------------------------
cmd_download() {
    local files force a f dest rc required problems=""
    files="$REQUIRED_FILES $DEFAULT_FILES"
    force=0
    for a in "$@"; do
        case "$a" in
            --extras|--all) files="$files $EXTRA_FILES" ;;
            --force) force=1 ;;
            *) die "Unknown option for download: $a (use --extras, --force)" ;;
        esac
    done
    command -v curl >/dev/null || die "curl is required."
    mkdir -p "$FILES_DIR"
    say "NMRPipe is free software from NIST IBBR, provided as-is; please do not redistribute"
    say "the downloaded files. Terms of use: https://www.ibbr.umd.edu/nmrpipe/install.html"
    for f in $files; do
        dest="$FILES_DIR/$f"
        if [ -n "${DOWNLOAD_ONLY:-}" ]; then case " $DOWNLOAD_ONLY " in *" $f "*) ;; *) continue ;; esac; fi
        case " $REQUIRED_FILES " in *" $f "*) required=1 ;; *) required=0 ;; esac
        if [ $force -eq 1 ]; then rm -f "$dest" "$dest.part" "$dest.verified"; fi
        if verified "$dest"; then say "$f already downloaded and checked, skipping"; continue; fi
        if [ -s "$dest" ] && [ ! -s "$dest.part" ]; then
            say "Checking existing $f (this reads the whole file; large archives take a minute)"
            if verify_file "$dest"; then say "$f is fine: $(describe_file "$dest")"; continue; fi
            warn "Existing $f doesn't read as a valid archive; downloading it again."
            mv -f "$dest" "$dest.bad"
        fi

        rc=0; fetch_with_resume "$f" "$dest.part" || rc=$?
        if [ $rc -ne 0 ]; then
            if [ $required -eq 1 ]; then
                die "Downloading $f stopped (curl error $rc). The partial file is kept; run './nmrpipe.sh download' again to resume."
            fi
            warn "Could not download optional file $f (curl error $rc); continuing."
            continue
        fi
        mv -f "$dest.part" "$dest"

        say "Checking $f"
        rc=0; verify_file "$dest" || rc=$?
        case $rc in
            0) say "$f OK: $(describe_file "$dest")"; record_remote "$f"; rm -f "$dest.bad" ;;
            1) mv -f "$dest" "$dest.error.html"
               problems="$problems $f"
               warn "The server sent an error page instead of $f (saved as $f.error.html). Try again later." ;;
            *) problems="$problems $f"
               warn "$f downloaded but can't be read as an archive: $(describe_file "$dest")."
               warn "It is kept. Compare its size with the number listed for $f on https://www.ibbr.umd.edu/nmrpipe/install.html."
               warn "If it differs, delete nmrpipe_files/$f and run './nmrpipe.sh download' again." ;;
        esac
    done
    chmod a+r "$FILES_DIR"/* 2>/dev/null || true
    chmod a+rx "$FILES_DIR"/*.com 2>/dev/null || true
    ls -l "$FILES_DIR" | grep -Ev '\.(verified|remote)$' || true
    for f in $REQUIRED_FILES; do
        [ -s "$FILES_DIR/$f" ] || die "Required file $f is missing; run './nmrpipe.sh download' again."
    done
    if [ -n "$problems" ]; then
        warn "Files with problems:$problems. The build may still work if install.com accepts them."
    else
        say "Done. Next: ./nmrpipe.sh build"
    fi
}

cmd_build() {
    need_docker
    for f in $REQUIRED_FILES; do
        [ -s "$FILES_DIR/$f" ] || die "nmrpipe_files/$f is missing. Run ./nmrpipe.sh download first."
    done
    say "Building $IMAGE for $PLATFORM (NMRPipe type: $NMR_TYPE)"
    DOCKER_BUILDKIT=1 docker build --platform "$PLATFORM" \
        --build-arg NMR_TYPE="$NMR_TYPE" \
        ${INSTALL_MSFONTS:+--build-arg INSTALL_MSFONTS="$INSTALL_MSFONTS"} \
        -t "$IMAGE" "$HERE" "$@" \
        || die "The image build failed; see the messages above. (Common causes: a damaged download, or try NMR_TYPE / PLATFORM as described in the README.)"
    if is_running; then warn "Restart the running container to use the new image: nmrpipe-docker restart"; fi
    say "Build complete. Next: ./nmrpipe.sh install-commands, then ./nmrpipe.sh start"
}

cmd_start() {
    need_docker; need_image
    local data; data="$(cd "$(abs_dir "${1:-.}")" && pwd -P)"   # default: the current folder
    check_shareable "$data"
    if is_running; then
        if path_under "$data" "$(container_mounts)"; then
            say "Already running; opening a terminal in $data"
            docker exec -d -w "$data" "$NAME" /usr/local/bin/nmr-exec \
                xterm -geometry 110x32 -title "NMRPipe shell" -e tcsh -l
        else
            remember_folder "$(share_root_for "$data")" || true
            warn "$data isn't shared with the running container yet. Run 'nmrpipe-docker restart' here to include it (this closes open NMRPipe windows)."
        fi
        open_browser; return
    fi
    say "Starting NMRPipe desktop (terminal opens in $data)"
    start_container "$data" "$AUTOSTART_NMRDRAW"
    local i=0
    while [ $i -lt 60 ]; do
        curl -fs -o /dev/null "http://localhost:$(container_port 6080)/vnc.html" && break
        sleep 1; i=$((i+1))
    done
    say "Ready."
    echo "  Browser : $(browser_url)"
    echo "  VNC     : vnc://127.0.0.1:$(container_port 5900)  (password: $VNC_PASSWORD)  e.g. Finder > Go > Connect to Server"
    echo "  Shared  : $(container_mounts | sed 's/:/, /g')  (same paths inside the container)"
    echo "  Stop    : nmrpipe-docker stop   (or ./nmrpipe.sh stop)"
    open_browser
}

cmd_stop() {
    need_docker
    local n stopped=0
    if docker ps -aq -f "name=^${NAME}\$" | grep -q .; then docker rm -f "$NAME" >/dev/null; stopped=1; fi
    for n in $(docker ps -aq -f label=nmrpipe.oneoff=1 -f "label=nmrpipe.user=$USER_TAG"); do docker rm -f "$n" >/dev/null; stopped=1; done
    if [ $stopped -eq 1 ]; then say "Stopped."; else say "Nothing to stop."; fi
}

run_doctor() {   # the project's current self-check, run inside the image (no rebuild needed for fixes)
    run_as_args
    if [ -f "$HERE/container/nmr-doctor" ]; then
        docker run --rm -i --platform "$PLATFORM" "${RUN_AS[@]}" --entrypoint /usr/local/bin/nmr-exec \
            "$IMAGE" bash -s < "$HERE/container/nmr-doctor"
    else
        docker run --rm --platform "$PLATFORM" "${RUN_AS[@]}" "$IMAGE" doctor
    fi
}

cmd_doctor() {
    need_docker; need_image
    run_doctor
}

cmd_install_commands() {
    need_docker; need_image
    local names n count=0 clashes="" hostpath
    names="$(docker run --rm --platform "$PLATFORM" --entrypoint cat "$IMAGE" /opt/nmrpipe/.commands 2>/dev/null)" \
        || die "This image has no command list; rebuild it with ./nmrpipe.sh build"
    mkdir -p "$BIN_DIR"
    find "$BIN_DIR" -type l -exec rm -f {} + 2>/dev/null || true
    ln -s "$SCRIPT" "$BIN_DIR/nmr"
    ln -s "$SCRIPT" "$BIN_DIR/nmrpipe-docker"
    hostpath="$(printf ':%s:' "$PATH" | sed "s|:$BIN_DIR:|:|g; s|^:||; s|:\$||")"
    for n in $names; do
        case "$n" in nmr|nmrpipe-docker|nmrpipe.sh) continue ;; esac
        [ -e "$BIN_DIR/$n" ] && continue          # case-insensitive duplicate on macOS
        ln -s "$SCRIPT" "$BIN_DIR/$n" 2>/dev/null || continue
        count=$((count+1))
        if (PATH="$hostpath"; command -v "$n" >/dev/null 2>&1); then clashes="$clashes $n"; fi
    done
    set_user_config PLATFORM "$PLATFORM"
    set_user_config NMRPIPE_IMAGE "$IMAGE"
    set_user_config NMRPIPE_CONTAINER "$NAME"
    set_user_config NMRPIPE_MOUNTS "$NMRPIPE_MOUNTS"
    say "Created $count NMRPipe commands, plus 'nmr' and 'nmrpipe-docker', in $BIN_DIR"
    [ -n "$clashes" ] && warn "These names already exist on your Mac, which takes precedence; use 'nmr NAME' for the NMRPipe version:$clashes"
    add_path_to_rc
    say "Shared with the container (same paths): $(echo "$NMRPIPE_MOUNTS" | sed 's/:/, /g')"
}

RC_BEGIN="# >>> nmrpipe-docker >>>"
RC_END="# <<< nmrpipe-docker <<<"

add_path_to_rc() {
    local sh rc line
    sh="$(basename "${SHELL:-/bin/zsh}")"
    case "$sh" in
        zsh)  rc="$HOME/.zshrc";  line="export PATH=\"\$PATH:$BIN_DIR\"" ;;
        bash) if [ "$(uname -s)" = Darwin ]; then rc="$HOME/.bash_profile"; else rc="$HOME/.bashrc"; fi
              line="export PATH=\"\$PATH:$BIN_DIR\"" ;;
        tcsh|csh) if [ -f "$HOME/.tcshrc" ]; then rc="$HOME/.tcshrc"; else rc="$HOME/.cshrc"; fi
              line="setenv PATH \"\${PATH}:$BIN_DIR\"" ;;
        fish) rc="$HOME/.config/fish/config.fish"; mkdir -p "$HOME/.config/fish"
              line="fish_add_path -a \"$BIN_DIR\"" ;;
        *)    warn "Unknown shell '$sh'. Add $BIN_DIR to the end of your PATH yourself."; return ;;
    esac
    if grep -qF "$RC_BEGIN" "$rc" 2>/dev/null; then
        say "PATH entry already present in $rc"
    else
        printf '\n%s\n%s\n%s\n' "$RC_BEGIN" "$line" "$RC_END" >> "$rc"
        say "Added $BIN_DIR to your PATH in $rc"
    fi
    say "Open a new terminal window (or run: source $rc) to start using the commands."
}

cmd_uninstall_commands() {
    local rc tmp
    rm -rf "$BIN_DIR" "$CONF_DIR/config" "$CONF_DIR/.browser-opened" "$FOLDERS_FILE"
    for rc in "$HOME/.zshrc" "$HOME/.bash_profile" "$HOME/.bashrc" "$HOME/.tcshrc" "$HOME/.cshrc" "$HOME/.config/fish/config.fish"; do
        if grep -qF "$RC_BEGIN" "$rc" 2>/dev/null; then
            tmp="$(mktemp)"
            awk -v b="$RC_BEGIN" -v e="$RC_END" '$0==b{skip=1} !skip{print} $0==e{skip=0}' "$rc" > "$tmp"
            cat "$tmp" > "$rc"; rm -f "$tmp"
            say "Removed PATH entry from $rc"
        fi
    done
    say "Terminal commands removed. (The image and your data are untouched.)"
}

cmd_x11() {   # an NMRPipe terminal as a native window
    need_docker; need_image
    cd "$(abs_dir "${1:-$PWD}")"
    NMRPIPE_DISPLAY=x11 exec_in_container gui-detached \
        xterm -geometry 110x32 -title "NMRPipe (container)" -e tcsh -l
}

cmd_share() {     # share [DIR]: remember a folder so the container includes it from its next start
    local d; d="$(cd "$(abs_dir "${1:-.}")" && pwd -P)"
    check_shareable "$d"
    if path_under "$d" "$NMRPIPE_MOUNTS"; then say "$d is already shared (inside $(echo "$NMRPIPE_MOUNTS" | tr ':' ' '))."; return; fi
    if remember_folder "$d"; then say "Remembered $d."; else say "$d is already remembered."; fi
    if is_running && ! path_under "$d" "$(container_mounts)"; then
        say "It will be shared from the next 'nmrpipe-docker restart' (until then, commands there use a one-off container)."
    fi
}

cmd_unshare() {   # unshare [DIR]: forget a remembered folder
    local d f tmp; d="$(cd "${1:-.}" 2>/dev/null && pwd -P || echo "$1")"
    [ -f "$FOLDERS_FILE" ] || { say "No remembered folders."; return; }
    tmp="$(mktemp)"
    while IFS= read -r f; do [ "$f" != "$d" ] && [ -n "$f" ] && echo "$f"; done < "$FOLDERS_FILE" > "$tmp"
    cat "$tmp" > "$FOLDERS_FILE"; rm -f "$tmp"
    say "Forgot $d (takes effect at the next restart)."
}

cmd_status() {
    need_docker
    if docker image inspect "$IMAGE" >/dev/null 2>&1; then
        echo "Image     : $IMAGE ($(docker image inspect -f '{{.Architecture}}' "$IMAGE"))"
    else
        echo "Image     : not built"
    fi
    if is_running; then
        echo "Container : $NAME, running -> $(browser_url)"
        echo "VNC       : vnc://127.0.0.1:$(container_port 5900)"
        echo "Shared    : $(container_mounts | sed 's/:/, /g')"
        [ -n "$(remembered_folders)" ] && echo "Remembered: $(remembered_folders | sed 's/:/, /g')  (shared from the next restart if not above)"
    else
        echo "Container : stopped (starts automatically on the first NMRPipe command)"
    fi
    echo "Platform  : $PLATFORM"
    if [ -L "$BIN_DIR/nmr" ]; then
        echo "Commands  : installed in $BIN_DIR ($(find "$BIN_DIR" -type l | wc -l | tr -d ' ') links)"
    elif [ -L "$SYSTEM_BIN/nmr" ]; then
        echo "Commands  : installed for all users in $SYSTEM_BIN"
    else
        echo "Commands  : not installed (run: ./nmrpipe.sh install-commands)"
    fi
    if [ "$NMRPIPE_DISPLAY" = browser ]; then echo "GUI       : browser desktop (NMRPIPE_DISPLAY=browser)"
    elif [ -f "$CONF_DIR/x11.env" ]; then echo "GUI       : native windows ($(grep DISPLAY= "$CONF_DIR/x11.env" | cut -d= -f2))"
    else echo "GUI       : native windows when available, else browser (NMRPIPE_DISPLAY=$NMRPIPE_DISPLAY)"; fi
}

# ---- System-wide installation (all users of this computer) ---------------------------
as_root() { if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi; }

cmd_install_system() {
    local prefix="$SYSTEM_PREFIX_DEFAULT" want_archive=0 archive="" a cmdfile
    [ "$(uname -s)" = Darwin ] && want_archive=1          # each Mac user has their own Docker
    for a in "$@"; do
        case "$a" in
            --prefix=*)          prefix="${a#--prefix=}" ;;
            --image-archive)     want_archive=1 ;;
            --no-image-archive)  want_archive=0 ;;
            *) die "Unknown option: $a (use --prefix=DIR, --image-archive, --no-image-archive)" ;;
        esac
    done
    case "$prefix" in /|/usr|/usr/local|/opt|/etc|"") die "Refusing to install into $prefix" ;; esac
    need_docker; need_image
    cmdfile="$(mktemp)"
    docker run --rm --platform "$PLATFORM" --entrypoint cat "$IMAGE" /opt/nmrpipe/.commands > "$cmdfile" 2>/dev/null \
        || die "This image has no command list; rebuild it with ./nmrpipe.sh build"
    [ "$(id -u)" = 0 ] || { say "Administrator rights are needed; you may be asked for your password."; sudo -v || die "sudo failed."; }
    as_root mkdir -p "$prefix"
    if [ $want_archive -eq 1 ]; then
        archive="$prefix/nmrpipe-image.tar.gz"
        say "Saving the image to $archive so other users don't have to build it (several GB, a few minutes)"
        docker save "$IMAGE" | gzip -1 | as_root tee "$archive.part" >/dev/null || die "Saving the image failed."
        as_root mv -f "$archive.part" "$archive"
        as_root chmod 644 "$archive"
    fi
    as_root bash "$SCRIPT" __install-system-root "$prefix" "$cmdfile" "$archive" "$PLATFORM" "$IMAGE"
    rm -f "$cmdfile"
}

cmd_install_system_root() {   # runs as root: copy files, create command links, write system config
    local prefix="$1" cmdfile="$2" archive="$3" platform="$4" image="$5" n f count=0 skipped=""
    [ "$(id -u)" = 0 ] || die "internal: needs root"
    mkdir -p "$prefix" "$SYSTEM_BIN"
    if [ "$HERE" != "$prefix" ]; then
        for f in nmrpipe.sh Dockerfile README.md .dockerignore; do
            [ -f "$HERE/$f" ] && cp "$HERE/$f" "$prefix/"
        done
        rm -rf "$prefix/container"; cp -R "$HERE/container" "$prefix/container"
    fi
    chmod -R a+rX "$prefix"; chmod 755 "$prefix/nmrpipe.sh"
    # Replace links from an earlier installation (only ones that point at our launcher).
    if [ -f "$prefix/installed-commands" ]; then
        while IFS= read -r n; do
            [ -n "$n" ] && [ -L "$SYSTEM_BIN/$n" ] && [ "$(readlink "$SYSTEM_BIN/$n")" = "$prefix/nmrpipe.sh" ] && rm -f "$SYSTEM_BIN/$n"
        done < "$prefix/installed-commands"
    fi
    : > "$prefix/installed-commands"
    for n in nmr nmrpipe-docker $(cat "$cmdfile"); do
        case "$n" in ""|*/*|nmrpipe.sh) continue ;; esac
        if [ -e "$SYSTEM_BIN/$n" ] || [ -L "$SYSTEM_BIN/$n" ]; then skipped="$skipped $n"; continue; fi
        if [ "$n" != nmr ] && [ "$n" != nmrpipe-docker ] && (PATH=/usr/bin:/bin:/usr/sbin:/sbin; command -v "$n" >/dev/null 2>&1); then
            skipped="$skipped $n"; continue      # never shadow a system command
        fi
        ln -s "$prefix/nmrpipe.sh" "$SYSTEM_BIN/$n" && echo "$n" >> "$prefix/installed-commands" && count=$((count+1))
    done
    {
        echo "# System-wide defaults for nmrpipe-docker (written by 'nmrpipe.sh install-system')."
        echo "# Users can override these in ~/.nmrpipe-docker/config or with environment variables."
        echo ": \"\${NMRPIPE_IMAGE:=$image}\""
        echo ": \"\${PLATFORM:=$platform}\""
        [ -n "$archive" ] && echo ": \"\${NMRPIPE_IMAGE_ARCHIVE:=$archive}\""
    } > "$SYSTEM_CONF"
    chmod 644 "$SYSTEM_CONF"
    say "Installed for all users: $count commands in $SYSTEM_BIN (including 'nmr' and 'nmrpipe-docker'), files in $prefix."
    [ -n "$skipped" ] && warn "Skipped because the name is already used on this system (available as 'nmr NAME'):$skipped"
    if [ "$(uname -s)" = Linux ]; then
        say "Each user needs permission to use Docker (e.g. membership of the 'docker' group)."
    else
        say "Each user needs Docker Desktop (or OrbStack) running in their own account; the image loads automatically on first use."
    fi
}

cmd_uninstall_system() {
    local prefix="$SYSTEM_PREFIX_DEFAULT"
    [ -f "$HERE/installed-commands" ] && prefix="$HERE"
    [ -f "$prefix/installed-commands" ] || die "No system-wide installation found in $prefix."
    [ "$(id -u)" = 0 ] || { say "Administrator rights are needed; you may be asked for your password."; sudo -v || die "sudo failed."; }
    as_root bash "$prefix/nmrpipe.sh" __uninstall-system-root "$prefix"
}

cmd_uninstall_system_root() {
    local prefix="$1" n
    [ "$(id -u)" = 0 ] || die "internal: needs root"
    [ -f "$prefix/installed-commands" ] && [ -f "$prefix/nmrpipe.sh" ] || die "$prefix doesn't look like an nmrpipe-docker installation."
    while IFS= read -r n; do
        [ -n "$n" ] && [ -L "$SYSTEM_BIN/$n" ] && [ "$(readlink "$SYSTEM_BIN/$n")" = "$prefix/nmrpipe.sh" ] && rm -f "$SYSTEM_BIN/$n"
    done < "$prefix/installed-commands"
    rm -f "$SYSTEM_CONF"
    rm -rf "$prefix"
    say "Removed the system-wide installation. (Docker images and users' data are untouched.)"
}

cmd_export_image() {
    local out="${1:-nmrpipe-image.tar.gz}"
    need_docker; need_image
    say "Saving $IMAGE to $out"
    docker save "$IMAGE" | gzip -1 > "$out" || die "Saving the image failed."
    say "Done. Others can load it with: docker load -i $out   (or set NMRPIPE_IMAGE_ARCHIVE=$out)"
}

# ---- setup: check (and optionally install) everything this needs ------------------------
SETUP_INSTALL=0; SETUP_YES=0; SETUP_PROBLEMS=0
ok()   { printf '  \033[1;32m[ok]\033[0m %s\n' "$*" >&2; }
miss() { printf '  \033[1;31m[missing]\033[0m %s\n' "$*" >&2; SETUP_PROBLEMS=$((SETUP_PROBLEMS+1)); }
note() { printf '  \033[1;33m[note]\033[0m %s\n' "$*" >&2; }
hint() { printf '        %s\n' "$*" >&2; }
section() { printf '\n\033[1m%s\033[0m\n' "$*" >&2; }

confirm() {   # confirm QUESTION: yes with --yes, otherwise ask on the terminal
    local a
    [ "$SETUP_YES" = 1 ] && return 0
    ( : < /dev/tty ) 2>/dev/null || return 1      # no terminal to ask on: treat as "no"
    printf '        %s [y/N] ' "$1" > /dev/tty
    read -r a < /dev/tty || return 1
    case "$a" in y|Y|yes|Yes|YES) return 0 ;; esac
    return 1
}

set_user_config() {   # set_user_config VAR VALUE: record a personal default in ~/.nmrpipe-docker/config
    local var="$1" val="$2" f="$CONF_DIR/config" tmp
    mkdir -p "$CONF_DIR"
    tmp="$(mktemp)"
    [ -f "$f" ] && grep -vF "\${$var:=" "$f" > "$tmp"
    [ -s "$tmp" ] || echo "# Personal settings for nmrpipe-docker. Environment variables override these." > "$tmp"
    printf ': "${%s:=%s}"\n' "$var" "$val" >> "$tmp"
    cat "$tmp" > "$f"; rm -f "$tmp"
}

find_brew() {
    local b
    for b in "$(command -v brew 2>/dev/null)" /opt/homebrew/bin/brew /usr/local/bin/brew; do
        [ -n "$b" ] && [ -x "$b" ] && { echo "$b"; return 0; }
    done
    return 1
}

brew_install() {   # brew_install [--cask] NAME...: install with Homebrew after asking
    local brew
    brew="$(find_brew)" || { hint "Homebrew is needed for automatic installation (see the Homebrew line above)."; return 1; }
    confirm "Install now with: brew install $*?" || return 1
    "$brew" install "$@"
}

setup_mac() {
    local ver major arch brew engine want="$1" mem="$2" e
    section "This Mac"
    ver="$(sw_vers -productVersion 2>/dev/null)"; major="${ver%%.*}"
    if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then arch="Apple Silicon"; else arch="Intel"; fi
    ok "macOS $ver on $arch"
    if brew="$(find_brew)"; then
        ok "Homebrew ($brew)"
    else
        note "Homebrew is not installed. It's only needed for '--install'. Get it from https://brew.sh :"
        hint '/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
    fi

    # Which container engine
    section "Container engine"
    engine="$want"
    [ -z "$engine" ] && [ "$NMRPIPE_ENGINE" != auto ] && engine="$NMRPIPE_ENGINE"
    if [ -z "$engine" ]; then
        for e in orbstack docker-desktop colima; do engine_installed "$e" && { engine="$e"; break; }; done
    fi
    if [ -z "$engine" ]; then
        if [ "${major:-0}" -ge 14 ] 2>/dev/null; then engine=orbstack; else engine=colima; fi
        local alts=""
        for e in orbstack docker-desktop colima; do [ "$e" = "$engine" ] || alts="${alts:+$alts or }--engine=$e"; done
        note "No container engine found. Suggested: $(engine_label "$engine"). Alternatives: $alts."
    fi
    case "$engine" in
        orbstack)
            [ "${major:-0}" -ge 14 ] 2>/dev/null || miss "OrbStack needs macOS 14 or newer (this Mac has $ver). Use --engine=colima instead."
            hint "Licence: free for personal use; work use (including universities and non-profits) needs a paid"
            hint "licence, or a free education licence you can request at https://orbstack.dev (subject to approval)." ;;
        docker-desktop)
            hint "Licence: free for personal use, education and small businesses (see docker.com/pricing)." ;;
        colima)
            hint "Licence: free and open source (MIT)." ;;
        *) die "Unknown engine '$engine' (use orbstack, docker-desktop or colima)." ;;
    esac
    if ! engine_installed "$engine"; then
        miss "$(engine_label "$engine") is not installed."
        case "$engine" in
            orbstack)       hint "Install: brew install --cask orbstack   (or download from https://orbstack.dev)" ;;
            docker-desktop) hint "Install: brew install --cask docker-desktop   (or download from https://www.docker.com/products/docker-desktop)" ;;
            colima)         hint "Install: brew install colima docker" ;;
        esac
        if [ "$SETUP_INSTALL" = 1 ]; then
            case "$engine" in
                orbstack)       brew_install --cask orbstack ;;
                docker-desktop) brew_install --cask docker-desktop ;;
                colima)         brew_install colima docker ;;
            esac && engine_installed "$engine" && { ok "$(engine_label "$engine") installed"; SETUP_PROBLEMS=$((SETUP_PROBLEMS-1)); }
        fi
    else
        ok "$(engine_label "$engine") is installed"
    fi
    NMRPIPE_ENGINE="$engine"; export DOCKER_CONTEXT; DOCKER_CONTEXT="$(engine_context "$engine")"
    # Remember the choice once it's real: the engine is installed, or you named it explicitly.
    if engine_installed "$engine" || [ -n "$want" ]; then
        set_user_config NMRPIPE_ENGINE "$engine"
        ok "nmrpipe-docker will use $(engine_label "$engine") (Docker context '$DOCKER_CONTEXT'), whatever other tools use"
    fi

    if engine_installed "$engine"; then
        if docker info >/dev/null 2>&1; then
            ok "$(engine_label "$engine") is running"
        elif [ "$SETUP_INSTALL" = 1 ] || confirm "Start $(engine_label "$engine") now?"; then
            if start_engine "$engine"; then ok "$(engine_label "$engine") is running"
            else
                miss "$(engine_label "$engine") did not start."
                [ "$engine" = docker-desktop ] && hint "On first launch Docker Desktop asks you to accept its terms: open it from Applications once."
            fi
        else
            note "$(engine_label "$engine") is not running; it starts automatically on the first NMRPipe command."
        fi
    fi

    # Engine-specific settings
    case "$engine" in
        orbstack)
            if [ -n "$mem" ] && command -v orb >/dev/null 2>&1; then
                if orb config set memory_mib "$((mem * 1024))" >/dev/null 2>&1; then ok "OrbStack memory limit set to $mem GB"
                else note "Could not set the memory limit; set it in OrbStack > Settings > System."; fi
            else
                hint "Memory: OrbStack uses memory as needed (capped at 8 GB by default). For very large spectra raise"
                hint "the cap with './nmrpipe.sh setup --memory=16' or in OrbStack > Settings."
            fi ;;
        docker-desktop)
            [ "$arch" = "Apple Silicon" ] && hint "Recommended: Settings > General > Virtual Machine Manager > Docker VMM (returns unused memory to macOS)."
            hint "Memory: Settings > Resources > Memory limit (default: half of this Mac's memory)." ;;
        colima)
            hint "Memory/CPUs are set when Colima starts, e.g.: colima start --cpu 4 --memory 8" ;;
    esac

    # XQuartz for native windows
    section "Native windows (XQuartz)"
    if mac_app XQuartz >/dev/null; then
        ok "XQuartz is installed (NMRDraw, bruker, varian open as Mac windows)"
    else
        note "XQuartz is not installed. Without it, GUI programs open in the browser desktop instead."
        hint "Install: brew install --cask xquartz   (or https://www.xquartz.org), then log out and back in."
        if [ "$SETUP_INSTALL" = 1 ] && brew_install --cask xquartz; then
            ok "XQuartz installed. Log out of macOS and back in before the first GUI program."
        fi
    fi
}

setup_linux() {
    local ID="" ID_LIKE="" VERSION_CODENAME="" UBUNTU_CODENAME="" PRETTY_NAME="" repo codename
    section "This computer"
    # shellcheck disable=SC1091
    [ -r /etc/os-release ] && . /etc/os-release
    ok "${PRETTY_NAME:-Linux} ($(uname -m))"
    case "$ID $ID_LIKE" in
        *ubuntu*) repo=ubuntu; codename="${UBUNTU_CODENAME:-$VERSION_CODENAME}" ;;
        *debian*) repo=debian; codename="$VERSION_CODENAME" ;;
        *) repo="" ;;
    esac

    section "Docker Engine"
    if ! command -v docker >/dev/null 2>&1; then
        miss "Docker is not installed."
        if [ -n "$repo" ]; then
            hint "Install from Docker's official repository (see README, or rerun with --install)."
            if [ "$SETUP_INSTALL" = 1 ] && confirm "Add Docker's apt repository for $repo '$codename' and install Docker Engine (uses sudo)?"; then
                as_root apt-get update &&
                as_root apt-get install -y ca-certificates curl &&
                as_root install -m 0755 -d /etc/apt/keyrings &&
                as_root curl -fsSL "https://download.docker.com/linux/$repo/gpg" -o /etc/apt/keyrings/docker.asc &&
                as_root chmod a+r /etc/apt/keyrings/docker.asc &&
                printf 'Types: deb\nURIs: https://download.docker.com/linux/%s\nSuites: %s\nComponents: stable\nArchitectures: %s\nSigned-By: /etc/apt/keyrings/docker.asc\n' \
                    "$repo" "$codename" "$(dpkg --print-architecture)" | as_root tee /etc/apt/sources.list.d/docker.sources >/dev/null &&
                if as_root apt-get update; then
                    as_root apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin
                else
                    miss "Docker's repository has no packages for '$codename' (yet)."
                    hint "Either install your distribution's package (sudo apt install docker.io), or edit"
                    hint "/etc/apt/sources.list.d/docker.sources to use the latest LTS release name (e.g. noble)."
                    false
                fi && command -v docker >/dev/null 2>&1 && { ok "Docker Engine installed"; SETUP_PROBLEMS=$((SETUP_PROBLEMS-1)); }
            fi
        else
            hint "Follow https://docs.docker.com/engine/install/ for your distribution."
        fi
    else
        ok "Docker $(docker --version 2>/dev/null | sed 's/^Docker version //; s/,.*//')"
    fi

    if command -v docker >/dev/null 2>&1; then
        local err rc=0
        err="$(docker info 2>&1 >/dev/null)" || rc=$?
        if [ $rc -eq 0 ]; then
            ok "Docker service is running"
            ok "Your account can use Docker"
        else
            case "$err" in
                *ermission\ denied*)
                    ok "Docker service is running"
                    if id -nG "$(id -un)" | tr ' ' '\n' | grep -qx docker; then
                        miss "You're in the 'docker' group, but this login session started before that."
                        hint "Log out and back in (or run: newgrp docker)."
                    else
                        miss "Your account can't use Docker yet."
                        hint "Allow it: sudo usermod -aG docker $(id -un)   then log out and back in."
                        hint "Note: the 'docker' group grants root-level privileges on this computer."
                        if [ "$SETUP_INSTALL" = 1 ] && confirm "Add $(id -un) to the docker group (uses sudo)?"; then
                            as_root usermod -aG docker "$(id -un)" && note "Done. Log out and back in for it to take effect."
                        fi
                    fi ;;
                *)
                    miss "The Docker service is not running."
                    hint "Start it (and at every boot): sudo systemctl enable --now docker"
                    if [ "$SETUP_INSTALL" = 1 ] && command -v systemctl >/dev/null 2>&1 \
                       && confirm "Start Docker now and at every boot (uses sudo)?"; then
                        as_root systemctl enable --now docker && docker info >/dev/null 2>&1 \
                            && { ok "Docker service running"; SETUP_PROBLEMS=$((SETUP_PROBLEMS-1)); }
                    fi ;;
            esac
        fi
    fi

    section "Native windows"
    if [ -n "${DISPLAY:-}" ]; then
        ok "Desktop display $DISPLAY (GUI programs open as normal windows)"
    else
        note "No desktop display in this session (e.g. over SSH). GUI programs will use the browser desktop."
    fi
    local p missing_x=""
    for p in xauth xset; do command -v "$p" >/dev/null 2>&1 || missing_x="$missing_x $p"; done
    if [ -z "$missing_x" ]; then
        ok "X utilities (xauth, xset)"
    else
        note "Missing X utilities:$missing_x (needed for native windows and NMRDraw's fonts)."
        [ -n "$repo" ] && hint "Install: sudo apt install xauth x11-xserver-utils"
        if [ "$SETUP_INSTALL" = 1 ] && [ -n "$repo" ] && confirm "Install xauth and x11-xserver-utils (uses sudo)?"; then
            as_root apt-get install -y xauth x11-xserver-utils && ok "X utilities installed"
        fi
    fi
}

setup_common() {
    local p free root
    section "Tools"
    for p in curl gzip tar; do
        if command -v "$p" >/dev/null 2>&1; then ok "$p"; else miss "$p is not installed"; fi
    done

    section "Disk space"
    free="$(df -Pk "$HERE" 2>/dev/null | awk 'NR==2 {print int($4/1048576)}')"
    if [ -n "$free" ]; then
        if [ "$free" -lt 10 ]; then miss "Only $free GB free where the NMRPipe files are downloaded ($HERE); about 10 GB is needed."
        else ok "$free GB free for the NMRPipe downloads ($HERE)"; fi
    fi
    if [ "$(uname -s)" = Linux ] && docker info >/dev/null 2>&1; then
        root="$(docker info --format '{{.DockerRootDir}}' 2>/dev/null)"
        free="$(df -Pk "${root:-/var/lib/docker}" 2>/dev/null | awk 'NR==2 {print int($4/1048576)}')"
        if [ -n "$free" ] && [ "$free" -lt 10 ]; then miss "Only $free GB free for Docker images (${root:-/var/lib/docker}); about 10 GB is needed."
        elif [ -n "$free" ]; then ok "$free GB free for Docker images (${root:-/var/lib/docker})"; fi
    fi

    section "NMRPipe"
    local have=1 f
    for f in $REQUIRED_FILES; do verified "$FILES_DIR/$f" || [ -s "$FILES_DIR/$f" ] || have=0; done
    if [ $have = 1 ]; then ok "Installation files downloaded"; else note "Installation files not downloaded yet"; fi
    if docker image inspect "$IMAGE" >/dev/null 2>&1; then ok "Image $IMAGE is built"; else note "Image $IMAGE is not built yet"; fi
    if [ -L "$BIN_DIR/nmr" ] || [ -L "$SYSTEM_BIN/nmr" ]; then ok "Terminal commands installed"; else note "Terminal commands not installed yet"; fi

    section "Next steps"
    if [ $SETUP_PROBLEMS -gt 0 ]; then
        printf '  Fix the %s item(s) marked [missing] above' "$SETUP_PROBLEMS" >&2
        [ "$SETUP_INSTALL" = 1 ] && printf '.\n' >&2 || printf ' (or rerun: ./nmrpipe.sh setup --install).\n' >&2
    fi
    [ $have = 1 ] || echo "  ./nmrpipe.sh download" >&2
    docker image inspect "$IMAGE" >/dev/null 2>&1 || echo "  ./nmrpipe.sh build" >&2
    { [ -L "$BIN_DIR/nmr" ] || [ -L "$SYSTEM_BIN/nmr" ]; } || echo "  ./nmrpipe.sh install-commands   (then open a new terminal)" >&2
    echo "  ./nmrpipe.sh doctor             (checks the NMRPipe installation inside the image)" >&2
}

cmd_setup() {
    local a want="" mem=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --install) SETUP_INSTALL=1 ;;
            --yes|-y)  SETUP_YES=1 ;;
            --engine=*) want="${1#--engine=}" ;;
            --engine)  shift; want="${1:-}" ;;
            --memory=*) mem="${1#--memory=}" ;;
            *) die "Unknown option: $1 (use --install, --yes, --engine=orbstack|docker-desktop|colima, --memory=GB)" ;;
        esac
        shift
    done
    case "$mem" in ""|*[!0-9]*) [ -n "$mem" ] && die "--memory takes a whole number of GB" ;; esac
    a="checking"; [ "$SETUP_INSTALL" = 1 ] && a="checking and installing"
    say "nmrpipe-docker setup: $a requirements"
    case "$(uname -s)" in
        Darwin) setup_mac "$want" "$mem" ;;
        Linux)  [ -z "$want" ] || [ "$want" = docker ] || warn "--engine applies to macOS only; Linux uses Docker Engine."
                setup_linux ;;
        *) die "Unsupported system: $(uname -s). See the README for Windows options." ;;
    esac
    setup_common
    [ $SETUP_PROBLEMS -eq 0 ]
}

# ---- New NMRPipe releases: detection and updating --------------------------------------
NMRPIPE_UPDATE_CHECK="${NMRPIPE_UPDATE_CHECK:-1}"            # weekly background check; 0 = off
NMRPIPE_UPDATE_CHECK_DAYS="${NMRPIPE_UPDATE_CHECK_DAYS:-7}"
ALL_FILES="$REQUIRED_FILES $DEFAULT_FILES $EXTRA_FILES"
IMAGE_REPO="${IMAGE%:*}"

last_headers() {   # keep only the final response's headers (after redirects), lower-case names
    tr -d '\r' | awk '/^HTTP\//{buf=""} {i = index($0, ":"); if (i > 0 && $0 !~ /^HTTP\//) $0 = tolower(substr($0, 1, i)) substr($0, i + 1); buf = buf $0 "\n"} END {printf "%s", buf}'
}

remote_meta() {   # remote_meta FILE: sets R_SIZE (bytes) and R_DATE as IBBR's server reports them
    local f="$1" h status
    R_SIZE=""; R_DATE=""
    h="$(curl -sIL --max-time 30 "${DL_BASE}${f}" 2>/dev/null | last_headers)"
    status="$(printf '%s\n' "$h" | awk 'NR==1 {print $2}')"
    if [ "$status" = 200 ] && ! printf '%s\n' "$h" | grep -qi '^content-type:.*html'; then
        R_SIZE="$(printf '%s\n' "$h" | awk '/^content-length:/ {print $2}' | tail -1)"
        R_DATE="$(printf '%s\n' "$h" | sed -n 's/^last-modified: *//p' | tail -1)"
    fi
    if [ -z "$R_SIZE" ] || [ "$R_SIZE" = 0 ]; then   # server ignores HEAD: ask for one byte instead
        h="$(curl -sL --max-time 30 -r 0-0 -D - -o /dev/null "${DL_BASE}${f}" 2>/dev/null | last_headers)"
        if ! printf '%s\n' "$h" | grep -qi '^content-type:.*html'; then
            R_SIZE="$(printf '%s\n' "$h" | sed -n 's/^content-range: *bytes [0-9]*-[0-9]*\/\([0-9]*\).*/\1/p' | tail -1)"
            [ -z "$R_DATE" ] && R_DATE="$(printf '%s\n' "$h" | sed -n 's/^last-modified: *//p' | tail -1)"
        fi
    fi
    case "$R_SIZE" in ""|*[!0-9]*) R_SIZE="" ;; esac
}

record_remote() {   # remember what the server said about a file we just downloaded
    local f="$1" dest="$FILES_DIR/$1"
    remote_meta "$f"
    printf 'size=%s\ndate=%s\nchecked=%s\n' "$(file_size "$dest")" "$R_DATE" "$(date +%Y-%m-%d)" > "$dest.remote"
}

check_updates() {   # check_updates [quiet]: sets UPD_CHANGED, UPD_UNKNOWN, UPD_SAME (file lists)
    local quiet="${1:-}" f dest local_size
    UPD_CHANGED=""; UPD_UNKNOWN=""; UPD_SAME=""
    for f in $ALL_FILES; do
        dest="$FILES_DIR/$f"
        if [ ! -s "$dest" ]; then
            # Half-finished earlier update: the old copy is kept as .prev
            [ -s "$dest.prev" ] && UPD_CHANGED="$UPD_CHANGED $f"
            continue
        fi
        local_size="$(file_size "$dest")"
        remote_meta "$f"
        if [ -z "$R_SIZE" ]; then
            UPD_UNKNOWN="$UPD_UNKNOWN $f"
            [ -n "$quiet" ] || note "$f: couldn't get details from the IBBR server"
        elif [ "$R_SIZE" != "$local_size" ]; then
            UPD_CHANGED="$UPD_CHANGED $f"
            [ -n "$quiet" ] || printf '  \033[1;33m[new]\033[0m %s: IBBR has a different version (%s bytes%s; yours: %s bytes)\n' \
                "$f" "$R_SIZE" "${R_DATE:+, dated $R_DATE}" "$local_size" >&2
        else
            UPD_SAME="$UPD_SAME $f"
            [ -n "$quiet" ] || ok "$f: up to date${R_DATE:+ ($R_DATE)}"
        fi
    done
}

has_downloads() {   # any NMRPipe file downloaded in this copy (or kept from an unfinished update)?
    local f
    for f in $ALL_FILES; do
        if [ -s "$FILES_DIR/$f" ] || [ -s "$FILES_DIR/$f.prev" ]; then return 0; fi
    done
    return 1
}

save_update_state() {   # save_update_state LIST: cache the result for the notices
    local l
    mkdir -p "$CONF_DIR"
    l="$(echo "$1" | tr -s ' ' ',' | sed 's/^,//; s/,$//')"
    echo "$(date +%s) ${l:-none}" > "$CONF_DIR/update-check"
}

maybe_check_updates() {   # weekly background check, and a one-line notice when a release is waiting
    local f="$CONF_DIR/update-check" now last="" avail=""
    [ "$NMRPIPE_UPDATE_CHECK" = 1 ] && [ -t 2 ] || return 0
    has_downloads || return 0                                  # nothing downloaded in this copy
    [ -f "$f" ] && read -r last avail < "$f"
    if [ -n "$avail" ] && [ "$avail" != none ]; then
        say "A new NMRPipe release is available from IBBR (changed: $avail). Update with: nmrpipe-docker update"
    fi
    now="$(date +%s)"
    case "$last" in ""|*[!0-9]*) last=0 ;; esac
    if [ $((now - last)) -gt $((NMRPIPE_UPDATE_CHECK_DAYS * 86400)) ]; then
        # Claim the check for an hour (so parallel commands don't all start one); a finished
        # check records the full interval. nohup keeps it alive if the terminal is closed.
        mkdir -p "$CONF_DIR"
        echo "$((now - NMRPIPE_UPDATE_CHECK_DAYS * 86400 + 3600)) ${avail:-none}" > "$f"
        ( nohup "$SCRIPT" __update-check-bg >/dev/null 2>&1 & )
    fi
}

cmd_update_check_bg() {
    check_updates quiet
    if [ -n "$UPD_CHANGED" ] || [ -z "$UPD_UNKNOWN" ]; then save_update_state "$UPD_CHANGED"; fi
}

self_update() {
    if git -C "$HERE" rev-parse --is-inside-work-tree >/dev/null 2>&1 && [ -n "$(git -C "$HERE" remote 2>/dev/null)" ]; then
        say "Updating nmrpipe-docker itself (git pull)"
        git -C "$HERE" pull --ff-only || die "git pull failed; resolve it in $HERE and retry."
    else
        say "This copy of nmrpipe-docker isn't a git checkout, so it can't update itself."
        say "Replace the files in $HERE with a newer version (nmrpipe_files/ and your settings are kept), then run install-commands."
    fi
}

cmd_update() {
    local a check_only=0 force=0 self=0 keep=0 todo f rc=0 extras="" had_image=0
    for a in "$@"; do
        case "$a" in
            --check) check_only=1 ;; --force) force=1 ;; --self) self=1 ;;
            --keep-previous) keep=1 ;; --yes|-y) SETUP_YES=1 ;;
            *) die "Unknown option: $a (use --check, --force, --yes, --keep-previous, --self)" ;;
        esac
    done
    if [ $self = 1 ]; then self_update; return; fi
    has_downloads \
        || die "No downloaded NMRPipe files in $FILES_DIR. Run download first (on a shared computer, run update from the administrator's copy)."
    command -v curl >/dev/null || die "curl is required."

    section "Checking IBBR for a new NMRPipe release"
    check_updates
    if [ -n "$UPD_CHANGED" ] || [ -z "$UPD_UNKNOWN" ]; then save_update_state "$UPD_CHANGED"; fi
    if [ $check_only = 1 ]; then
        if [ -n "$UPD_CHANGED" ]; then say "Update available. Install it with: nmrpipe-docker update"; return 2; fi
        if [ -n "$UPD_UNKNOWN" ] && [ -z "$UPD_SAME" ]; then warn "Could not check (IBBR server unreachable?)."; return 1; fi
        say "NMRPipe is up to date."; return 0
    fi

    todo="$UPD_CHANGED"
    if [ $force = 1 ]; then
        todo=""
        for f in $ALL_FILES; do
            if [ -s "$FILES_DIR/$f" ] || [ -s "$FILES_DIR/$f.prev" ]; then todo="$todo $f"; fi
        done
    fi
    if [ -z "$todo" ]; then
        if [ -n "$UPD_UNKNOWN" ] && [ -z "$UPD_SAME" ]; then
            die "Could not reach the IBBR server to check. Try again later, or use 'update --force' to download everything again."
        fi
        say "NMRPipe is up to date; nothing to do."; return 0
    fi

    need_docker
    section "Updating:$todo"
    hint "New files are downloaded, the image is rebuilt and checked with 'doctor'. If anything fails,"
    hint "the previous image and files are put back automatically."
    if ! confirm "Go ahead?"; then
        [ -t 0 ] || warn "Not running interactively; add --yes to update without asking."
        return 1
    fi

    # 1. New files (old ones kept as .prev until the new build has passed its checks)
    for f in $todo; do
        [ -s "$FILES_DIR/$f" ] && mv -f "$FILES_DIR/$f" "$FILES_DIR/$f.prev"
        rm -f "${FILES_DIR:?}/${f:?}.verified" "${FILES_DIR:?}/${f:?}.remote"
        case " $EXTRA_FILES " in *" $f "*) extras="--extras" ;; esac
    done
    # shellcheck disable=SC2086
    DOWNLOAD_ONLY="$todo" cmd_download $extras

    # 2. Rebuild, keeping the current image as :previous
    if docker image inspect "$IMAGE" >/dev/null 2>&1; then
        had_image=1; docker tag "$IMAGE" "$IMAGE_REPO:previous"
    fi
    # A separate process, so a failure inside the build can't be mistaken for success.
    NMR_TYPE="$NMR_TYPE" PLATFORM="$PLATFORM" bash "$SCRIPT" build || rc=$?
    if [ $rc -eq 0 ]; then
        say "Checking the new image"
        run_doctor >&2 || rc=$?
    fi

    # 3. Roll back if the build or the check failed
    if [ $rc -ne 0 ]; then
        warn "The new NMRPipe version didn't build or didn't pass its checks; restoring the previous one."
        if [ $had_image = 1 ]; then
            # Keep the new image for inspection only if the build actually produced one.
            if [ "$(docker image inspect -f '{{.Id}}' "$IMAGE" 2>/dev/null)" != "$(docker image inspect -f '{{.Id}}' "$IMAGE_REPO:previous" 2>/dev/null)" ]; then
                docker tag "$IMAGE" "$IMAGE_REPO:failed" 2>/dev/null
            fi
            docker tag "$IMAGE_REPO:previous" "$IMAGE" && docker image rm "$IMAGE_REPO:previous" >/dev/null 2>&1
        fi
        for f in $todo; do
            if [ -s "$FILES_DIR/$f.prev" ]; then
                [ -s "$FILES_DIR/$f" ] && mv -f "$FILES_DIR/$f" "$FILES_DIR/$f.failed"
                mv -f "$FILES_DIR/$f.prev" "$FILES_DIR/$f"
            fi
        done
        die "Update rolled back; you're still on the previous version. The new files are kept as *.failed in $FILES_DIR (and the image as $IMAGE_REPO:failed) for inspection."
    fi

    # 4. Success: tidy up, refresh commands, restart
    for f in $todo; do rm -f "${FILES_DIR:?}/${f:?}.prev" "${FILES_DIR:?}/${f:?}.failed"; done
    docker image rm "$IMAGE_REPO:failed" >/dev/null 2>&1 || true        # leftovers of earlier attempts
    if [ $had_image = 1 ] && [ $keep = 0 ]; then
        docker image rm "$IMAGE_REPO:previous" >/dev/null 2>&1 || true
    elif [ $had_image = 1 ]; then
        say "The previous image is kept as $IMAGE_REPO:previous (remove with: docker image rm $IMAGE_REPO:previous)."
    fi
    save_update_state ""
    if [ -L "$BIN_DIR/nmr" ]; then cmd_install_commands >/dev/null 2>&1 && say "Terminal commands refreshed."; fi
    if [ -L "$SYSTEM_BIN/nmr" ]; then
        say "Shared installation: an administrator should now run './nmrpipe.sh install-system' to refresh it"
        say "(on Macs this also refreshes the shared image file for other users)."
    fi
    if is_running; then
        if confirm "Restart your NMRPipe container now so it uses the new version? (Open NMRPipe windows will close.)"; then
            cmd_stop; say "It starts again with the new version on your next NMRPipe command."
        else
            say "Your running container still uses the old version until: nmrpipe-docker restart"
        fi
    fi
    say "NMRPipe updated."
}

# ---- Uninstall everything ---------------------------------------------------------------
cmd_uninstall() {
    local a all=0 system=0
    for a in "$@"; do
        case "$a" in
            --all) all=1 ;; --system) system=1 ;; --yes|-y) SETUP_YES=1 ;;
            *) die "Unknown option: $a (use --all, --system, --yes)" ;;
        esac
    done
    section "Uninstalling nmrpipe-docker for $(id -un)"
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        cmd_stop
    fi
    cmd_uninstall_commands
    if [ $system = 1 ]; then
        cmd_uninstall_system
    elif [ -L "$SYSTEM_BIN/nmr" ]; then
        note "A shared installation for all users also exists; an administrator can remove it with: ./nmrpipe.sh uninstall --system"
    fi
    if command -v docker >/dev/null 2>&1 && docker image inspect "$IMAGE" >/dev/null 2>&1; then
        [ "$(uname -s)" = Linux ] && note "On Linux the image is shared by all users of this computer."
        if [ $all = 1 ] || confirm "Remove the NMRPipe Docker image (frees several GB)?"; then
            docker image rm "$IMAGE" >/dev/null && ok "Removed image $IMAGE"
            docker image rm "$IMAGE_REPO:previous" "$IMAGE_REPO:failed" >/dev/null 2>&1 || true
        else
            note "Kept the image $IMAGE (remove later with: docker image rm $IMAGE)"
        fi
    fi
    if [ -d "$FILES_DIR" ] && [ "$(basename "$FILES_DIR")" = nmrpipe_files ]; then
        if [ $all = 1 ] || confirm "Delete the downloaded NMRPipe files in $FILES_DIR?"; then
            rm -rf "${FILES_DIR:?}" && ok "Deleted $FILES_DIR"
        else
            note "Kept the downloaded files in $FILES_DIR"
        fi
    fi
    case "$CONF_DIR" in ""|/|"$HOME"|"$HOME/") ;; *)
        if [ -d "$CONF_DIR" ]; then
            if [ $all = 1 ] || confirm "Delete your nmrpipe-docker settings and remembered folders ($CONF_DIR)?"; then
                rm -rf "${CONF_DIR:?}" && ok "Deleted $CONF_DIR"
            else
                note "Kept your settings in $CONF_DIR"
            fi
        fi ;;
    esac
    [ $all = 1 ] || hint "To remove everything without being asked: ./nmrpipe.sh uninstall --all --yes"
    section "Not removed"
    hint "This folder ($HERE): delete it yourself if you no longer need it."
    if [ "$(uname -s)" = Darwin ]; then
        hint "XQuartz and OrbStack / Docker Desktop / Colima: other software may use them; uninstall them like any Mac app"
        hint "(or: brew uninstall --cask xquartz orbstack)."
    else
        hint "Docker Engine: other software may use it; remove it with your package manager if not."
    fi
}

usage() { sed -n '2,/^$/p' "$SCRIPT" | sed '/^$/d; s/^# \{0,1\}//'; }

launcher_main() {
    local cmd="${1:-help}"; [ $# -gt 0 ] && shift
    case "$cmd" in status|start|gui|desktop|open|doctor|setup|shell) maybe_check_updates ;; esac
    case "$cmd" in
        setup)    cmd_setup "$@" ;;
        update)   cmd_update "$@" ;;
        uninstall) cmd_uninstall "$@" ;;
        __update-check-bg) cmd_update_check_bg ;;
        download) cmd_download "$@" ;;
        build)    cmd_build "$@" ;;
        install-commands)   cmd_install_commands ;;
        install-system)     cmd_install_system "$@" ;;
        uninstall-system)   cmd_uninstall_system ;;
        __install-system-root)   cmd_install_system_root "$@" ;;
        __uninstall-system-root) cmd_uninstall_system_root "$@" ;;
        export-image)       cmd_export_image "$@" ;;
        uninstall-commands) cmd_uninstall_commands ;;
        start|gui|desktop)  cmd_start "$@" ;;
        share)    cmd_share "$@" ;;
        unshare)  cmd_unshare "$@" ;;
        stop)     cmd_stop ;;
        restart)  cmd_stop; AUTOSTART_NMRDRAW="${AUTOSTART_NMRDRAW_ON_RESTART:-0}" cmd_start "$@" ;;
        shell)    need_docker; need_image; nmr_main ;;
        run)      need_docker; need_image; [ $# -gt 0 ] || die "Usage: run COMMAND [ARGS...]"; nmr_main "$@" ;;
        x11|xquartz|terminal) cmd_x11 "$@" ;;
        doctor)   cmd_doctor ;;
        open)     open_browser ;;
        status)   cmd_status ;;
        logs)     need_docker; docker logs "$NAME" ;;
        help|-h|--help) usage ;;
        *) usage; die "Unknown command: $cmd" ;;
    esac
}

# ---- Dispatch on the name this script was called by ---------------------------------
case "$INVOKED" in
    nmr)                                  nmr_main "$@" ;;
    nmrpipe-docker|"$(basename "$SCRIPT")") launcher_main "$@" ;;
    *)  if [ -L "$0" ]; then exec_in_container "$(mode_for "$INVOKED")" "$INVOKED" "$@"
        else launcher_main "$@"; fi ;;
esac
