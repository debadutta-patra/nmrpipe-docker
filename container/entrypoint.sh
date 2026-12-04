#!/bin/bash
# Container entrypoint: loads the NMRPipe environment, then runs the request.
#   desktop  (default) virtual X desktop reachable by browser (noVNC) or VNC
#   shell              interactive C shell with NMRPipe set up
#   doctor             installation self-check
#   <anything else>    run as a command, e.g. `nmrPipe -help` or `./fid.com`
set -e

NMRPIPE_HOME="${NMRPIPE_HOME:-/opt/nmrpipe}"
if [ -f "$NMRPIPE_HOME/nmrpipe.env.sh" ]; then
    # shellcheck disable=SC1091
    . "$NMRPIPE_HOME/nmrpipe.env.sh"
fi

# Use the host user's file-creation mask (e.g. 002 for group-writable lab folders).
case "${NMR_UMASK:-}" in [0-7][0-7][0-7]|[0-7][0-7][0-7][0-7]) umask "$NMR_UMASK" ;; esac
# Running as the host user's UID (multi-user setups): use a private, writable home
# seeded with the default C-shell and desktop settings.
if [ ! -w "${HOME:-/nonexistent}" ] || [ "$(id -u)" != "$(stat -c %u "$HOME" 2>/dev/null)" ]; then
    NMR_HOME="/tmp/nmrhome-$(id -u)"
    if [ ! -d "$NMR_HOME" ]; then
        mkdir -p "$NMR_HOME" && cp -R /home/nmr/. "$NMR_HOME"/ 2>/dev/null
        chmod -R u+rwX "$NMR_HOME" 2>/dev/null
    fi
    export HOME="$NMR_HOME"
fi

case "${1:-desktop}" in
    desktop) shift || true; exec /usr/local/bin/start-desktop.sh "$@" ;;
    shell)   shift; exec tcsh -l "$@" ;;
    doctor)  shift; exec /usr/local/bin/nmr-doctor "$@" ;;
    *)       exec "$@" ;;
esac
