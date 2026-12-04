#!/bin/bash
# Starts a virtual X display with a light window manager, a terminal, and
# VNC/noVNC servers so NMRDraw can be used from a Mac browser or Screen Sharing.
set -u

NMRPIPE_HOME="${NMRPIPE_HOME:-/opt/nmrpipe}"
export DISPLAY="${DISPLAY:-:99}"
GEOMETRY="${GEOMETRY:-1680x1050}"
VNC_PORT="${VNC_PORT:-5900}"
NOVNC_PORT="${NOVNC_PORT:-6080}"
VNC_PASSWORD="${VNC_PASSWORD:-nmrpipe}"
NMR_TYPE="${NMR_TYPE:-$(cat "$NMRPIPE_HOME/.nmrtype" 2>/dev/null || echo unknown)}"
RUNDIR="${XDG_RUNTIME_DIR:-/tmp/nmr-desktop-$(id -u)}"
mkdir -p "$RUNDIR"
LOG="$RUNDIR/log"
mkdir -p "$LOG"

log() { echo "[nmrpipe] $*"; }

cleanup() { kill $(jobs -p) 2>/dev/null; exit 0; }
trap cleanup TERM INT

# --- X server -----------------------------------------------------------------
display_num="${DISPLAY#:}"; display_num="${display_num%%.*}"
rm -f "/tmp/.X${display_num}-lock" "/tmp/.X11-unix/X${display_num}" 2>/dev/null

fontpath=""
for d in /usr/share/fonts/X11/misc /usr/share/fonts/X11/75dpi /usr/share/fonts/X11/100dpi \
         /usr/share/fonts/X11/Type1 /usr/share/fonts/X11/100dpi/:unscaled /usr/share/fonts/X11/75dpi/:unscaled; do
    [ -d "${d%/:unscaled}" ] && fontpath="${fontpath:+$fontpath,}$d"
done
fontpath="${fontpath:+$fontpath,}built-ins"

log "Starting virtual display $DISPLAY ($GEOMETRY)"
Xvfb "$DISPLAY" -screen 0 "${GEOMETRY}x24" -nolisten tcp -noreset -ac -fp "$fontpath" >"$LOG/xvfb.log" 2>&1 &
for _ in $(seq 1 50); do xdpyinfo >/dev/null 2>&1 && break; sleep 0.2; done
if ! xdpyinfo >/dev/null 2>&1; then
    log "ERROR: X server did not start"; cat "$LOG/xvfb.log"; exit 1
fi

# NMRPipe's own Lucida / Open Look fonts, needed by nmrDraw (XView).
while IFS= read -r d; do
    [ -n "$d" ] && [ -d "$d" ] && xset +fp "$d" >/dev/null 2>&1
done < "$NMRPIPE_HOME/.fontdirs" 2>/dev/null
if [ -f "$NMRPIPE_HOME/com/font.com" ]; then
    tcsh -f -c "source $NMRPIPE_HOME/com/nmrInit.$NMR_TYPE.com >& /dev/null; source $NMRPIPE_HOME/com/font.com" >"$LOG/font.log" 2>&1 || true
fi
xset fp rehash >/dev/null 2>&1 || true
xsetroot -solid '#2b3a42' 2>/dev/null || true

# --- Window manager -------------------------------------------------------------
fluxbox >"$LOG/fluxbox.log" 2>&1 &

# --- VNC + browser access -------------------------------------------------------
x11vnc -storepasswd "$VNC_PASSWORD" "$RUNDIR/vncpass" >/dev/null 2>&1
x11vnc -display "$DISPLAY" -rfbport "$VNC_PORT" -rfbauth "$RUNDIR/vncpass" \
       -forever -shared -noxdamage -quiet >"$LOG/x11vnc.log" 2>&1 &
websockify --web /usr/share/novnc "$NOVNC_PORT" "localhost:$VNC_PORT" >"$LOG/novnc.log" 2>&1 &

# --- Starting windows -----------------------------------------------------------
cd "${START_DIR:-$HOME}" 2>/dev/null || cd "$HOME" || exit 1
xterm -geometry 110x32+20+20 -title "NMRPipe shell ($NMR_TYPE)" -e tcsh -l >"$LOG/xterm.log" 2>&1 &
if [ "${AUTOSTART_NMRDRAW:-0}" = "1" ]; then
    (sleep 1; nmrDraw >"$LOG/nmrdraw.log" 2>&1) &
fi

log "Desktop ready."
log "  Browser: http://localhost:${NOVNC_PORT}/vnc.html?autoconnect=1&resize=scale"
log "  VNC:     vnc://localhost:${VNC_PORT}   (password: as set by VNC_PASSWORD)"
log "  Logs:    $LOG inside the container"

# Keep running while the X server is alive.
while kill -0 "$(pgrep -f "Xvfb $DISPLAY" | head -1)" 2>/dev/null; do sleep 5; done
log "X server exited."
