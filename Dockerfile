# NMRPipe + NMRDraw in a container, for macOS (Intel and Apple Silicon) hosts.
#
# NMRPipe itself is NOT downloaded by this Dockerfile and is not redistributed:
# run `./nmrpipe.sh download` first, which fetches the official installation
# files from NIST IBBR into ./nmrpipe_files/. They are bind-mounted only for
# the install step, so the tarballs never end up in an image layer.
#
# Build (the launcher does this for you):
#   docker build --platform linux/arm64 -t nmrpipe:latest .   # Apple Silicon
#   docker build --platform linux/amd64 -t nmrpipe:latest .   # Intel Mac

FROM ubuntu:22.04

# NMRPipe platform type. "auto" picks linux235_arm64 on arm64 and
# linux235_64 on amd64 (both built by IBBR on Ubuntu 22, matching this base).
ARG NMR_TYPE=auto
# Microsoft core fonts help Helvetica-style text in NMRWish apps (bruker, varian).
# They are fetched from SourceForge at build time; failure is non-fatal.
ARG INSTALL_MSFONTS=1

ENV DEBIAN_FRONTEND=noninteractive \
    TZ=Etc/UTC \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    NMRPIPE_HOME=/opt/nmrpipe

# --- System packages: C shell, X11 libs, fonts, virtual display + VNC/noVNC ---
RUN set -eux; \
    arch="$(dpkg --print-architecture)"; \
    if [ "$arch" = "amd64" ]; then dpkg --add-architecture i386; fi; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        tcsh xterm gawk bc file less nano vim-tiny procps psmisc curl ca-certificates \
        libx11-6 libxext6 libxt6 libxmu6 libxpm4 libxft2 libxss1 libsm6 libice6 libxrender1 \
        libncurses5 libtinfo5 libgl1 libglu1-mesa \
        x11-utils x11-xserver-utils xfonts-utils \
        xfonts-base xfonts-75dpi xfonts-100dpi xfonts-scalable \
        fonts-dejavu-core fonts-liberation \
        xvfb x11vnc fluxbox novnc websockify; \
    if [ "$arch" = "amd64" ]; then \
        apt-get install -y --no-install-recommends \
            libc6:i386 libx11-6:i386 libxext6:i386 libxt6:i386 libxmu6:i386 \
            libsm6:i386 libice6:i386 libxpm4:i386 libncurses5:i386; \
    fi; \
    if [ "$INSTALL_MSFONTS" = "1" ]; then \
        echo "ttf-mscorefonts-installer msttcorefonts/accepted-mscorefonts-eula select true" | debconf-set-selections; \
        apt-get install -y --no-install-recommends ttf-mscorefonts-installer \
          || { echo "WARNING: MS core fonts could not be installed; continuing without them."; \
               apt-get purge -y ttf-mscorefonts-installer || true; }; \
    fi; \
    ln -sf vnc.html /usr/share/novnc/index.html; \
    rm -rf /var/lib/apt/lists/*

# --- Install NMRPipe from the official files in ./nmrpipe_files ---
COPY container/install-nmrpipe.sh /usr/local/bin/install-nmrpipe.sh
RUN --mount=type=bind,source=nmrpipe_files,target=/nmrsrc,rw \
    bash /usr/local/bin/install-nmrpipe.sh /nmrsrc "$NMRPIPE_HOME" "$NMR_TYPE"

# --- Non-root user with C shell as login shell (NMRPipe expects csh) ---
RUN set -eux; \
    useradd -m -u 1000 -s /usr/bin/tcsh nmr; \
    mkdir -p /data && chown nmr:nmr /data
COPY --chown=nmr:nmr container/cshrc /home/nmr/.cshrc
COPY --chown=nmr:nmr container/fluxbox/ /home/nmr/.fluxbox/
COPY container/entrypoint.sh container/start-desktop.sh container/nmr-doctor container/nmr-exec /usr/local/bin/
RUN chmod 755 /usr/local/bin/entrypoint.sh /usr/local/bin/start-desktop.sh /usr/local/bin/nmr-doctor /usr/local/bin/nmr-exec \
    && chown -R nmr:nmr /home/nmr

USER nmr
WORKDIR /data
ENV DISPLAY=:99 \
    GEOMETRY=1680x1050 \
    AUTOSTART_NMRDRAW=0

EXPOSE 6080 5900
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
CMD ["desktop"]
