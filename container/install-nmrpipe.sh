#!/bin/bash
# Installs NMRPipe from the official IBBR files and records its environment.
# Usage: install-nmrpipe.sh <source-dir> <install-dir> [nmr-type|auto]
set -euo pipefail

SRC="${1:?source dir with install.com, binval.com and .tZ files}"
DEST="${2:?install dir}"
TYPE="${3:-auto}"

if [ "$TYPE" = "auto" ]; then
    case "$(uname -m)" in
        aarch64|arm64) TYPE=linux235_arm64 ;;
        x86_64|amd64)  TYPE=linux235_64 ;;
        *) echo "ERROR: unsupported architecture $(uname -m)" >&2; exit 1 ;;
    esac
fi

for f in install.com binval.com NMRPipeX.tZ s.tZ; do
    if [ ! -s "$SRC/$f" ]; then
        echo "ERROR: $f is missing from nmrpipe_files/. Run ./nmrpipe.sh download first." >&2
        exit 1
    fi
done

mkdir -p "$DEST"
cd "$DEST"
cp "$SRC/install.com" "$SRC/binval.com" .
chmod a+rx install.com binval.com

echo "=== Installing NMRPipe (type $TYPE) into $DEST ==="
# +nopost skips the graphics tests, which need a display.
# Success is judged by the files it creates below, not by its exit status.
./install.com +type "$TYPE" +src "$SRC" +nopost < /dev/null 2>&1 | tee "$DEST/install.log" \
    || echo "(install.com exited with a non-zero status; checking the result)"

# Companion packages (TALOS-N, SMILE) unpack into the install folder if install.com skipped them.
for extra in talos_nmrPipe.tZ plugin.smile.tZ; do
    if [ -s "$SRC/$extra" ] && ! grep -q "$extra" "$DEST/install.log"; then
        echo "Unpacking $extra"
        gzip -dc "$SRC/$extra" | tar -xf - -C "$DEST"
    fi
done

INIT="$DEST/com/nmrInit.$TYPE.com"
DYN="$DEST/dynamo/com/dynInit.com"
if [ ! -f "$INIT" ]; then
    echo "ERROR: $INIT was not created; see install.log above." >&2
    echo "Contents of $DEST/com:" >&2; ls "$DEST/com" >&2 || true
    exit 1
fi
echo "$TYPE" > "$DEST/.nmrtype"

# Capture what nmrInit (+ dynInit) adds to the environment, as a bash file,
# so nmrPipe also works from bash, `docker exec` and `docker run <cmd>`.
SKIP='^(SHLVL|_|PWD|OLDPWD|HOME|USER|LOGNAME|SHELL|TERM|HOST|HOSTTYPE|VENDOR|OSTYPE|MACHTYPE|GROUP|REMOTEHOST|DISPLAY)='
tcsh -f -c 'env' | sort > /tmp/nmr_env0
tcsh -f -c "source '$INIT'; if ( -e '$DYN' ) source '$DYN'; env" | sort > /tmp/nmr_env1
{
    echo "# Generated at build time from $INIT"
    printf 'export NMR_TYPE=%q\n' "$TYPE"
    comm -13 /tmp/nmr_env0 /tmp/nmr_env1 | grep -Ev "$SKIP" | while IFS= read -r line; do
        case "$line" in *=*) ;; *) continue ;; esac
        printf 'export %s=%q\n' "${line%%=*}" "${line#*=}"
    done
} > "$DEST/nmrpipe.env.sh"
rm -f /tmp/nmr_env0 /tmp/nmr_env1

# Names of every command NMRPipe puts on PATH (used to create host-side shims).
NEWPATH="$(bash -c ". '$DEST/nmrpipe.env.sh'; echo \"\$PATH\"")"
(
    IFS=':'
    for d in $NEWPATH; do
        case "$d" in
            "$DEST"/*) [ -d "$d" ] && find "$d" -maxdepth 1 \( -type f -o -type l \) -perm -u+x -printf '%f\n' ;;
        esac
    done
) | grep -E '^[A-Za-z0-9._+-]+$' | grep -Ev '\.exe$|^nmrInit|^dynInit|^font\.com$' | sort -u > "$DEST/.commands"
echo "Recorded $(wc -l < "$DEST/.commands") NMRPipe commands"

# X font directories shipped with NMRPipe (exported to XQuartz in that mode).
find "$DEST" -name fonts.dir -printf '%h\n' 2>/dev/null | sort -u > "$DEST/.fontdirs" || true

# Sanity check.
if ! bash -c ". '$DEST/nmrpipe.env.sh' && command -v nmrPipe >/dev/null && command -v nmrDraw >/dev/null"; then
    echo "ERROR: nmrPipe/nmrDraw are not on PATH after install. Captured environment:" >&2
    cat "$DEST/nmrpipe.env.sh" >&2
    exit 1
fi
chmod -R a+rX "$DEST"

echo "=== NMRPipe installed: type $TYPE ==="
