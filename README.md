# NMRPipe + NMRDraw in a container (macOS and Linux)

This project runs NMRPipe and its graphical tools (NMRDraw, `bruker`, `varian`, …) inside a Linux container, on any Mac (Intel or Apple Silicon) and on Linux workstations. NMRDraw no longer runs natively on current macOS (IBBR's own Mac builds ship without it), so a Linux environment is the practical route, and a container is much lighter than a full virtual machine.

How it looks in use:

- **Commands in your normal terminal.** `nmrPipe`, `bruk2pipe`, `showhdr`, `basicFT2.com` and the rest run as if NMRPipe were installed locally, on the folder you're in.
- **GUI programs as normal windows.** `nmrDraw`, `bruker`, `varian` and other GUIs open as ordinary windows: through XQuartz on a Mac, directly on a Linux desktop.
- **Or in your browser.** Without a native display, the same programs open in a small Linux desktop in your browser (`nmrpipe-docker open`).
- **Shared computers.** One administrator install can serve every user of a lab machine (see [Shared computers](#shared-computers-installing-for-all-users)).

**Contents:** [Requirements](#requirements) · [Installation](#installation) · [Using NMRPipe](#using-nmrpipe-from-the-terminal) · [Other commands](#other-commands) · [Settings](#settings) · [Troubleshooting](#troubleshooting) · [Shared computers](#shared-computers-installing-for-all-users) · [Updating](#updating-nmrpipe) · [Uninstalling](#uninstalling) · [Licensing](#licensing)

## Requirements

`./nmrpipe.sh setup` checks everything below for you and prints the exact fix for anything missing. `./nmrpipe.sh setup --install` installs the missing pieces, asking before each step. The details below explain each requirement and how to get it by hand.

### Common to all systems

| What | Why | How to get it |
|---|---|---|
| About **10 GB free disk space** | NMRPipe installation files (several GB) plus the built image | Check with `df -h .` in the project folder |
| **Internet access** to `www.ibbr.umd.edu` | Downloading NMRPipe (once) | The download is large and the server can be slow (an hour is possible); it resumes if interrupted |
| `curl`, `gzip`, `tar` | Downloading and checking the files | Pre-installed on macOS and almost every Linux |
| This project folder | The launcher and image recipe | Unzip it anywhere, e.g. `~/nmrpipe-docker` |

### macOS

| What | Required? | How to get it |
|---|---|---|
| **macOS 14 (Sonoma) or newer** for OrbStack; recent macOS for Docker Desktop; older Macs can use Colima | Yes | Apple menu → *About This Mac* shows your version |
| **A container engine**: OrbStack (recommended), Docker Desktop, *or* Colima; see the comparison below | Yes, one of them | `brew install --cask orbstack` · `brew install --cask docker-desktop` · `brew install colima docker` |
| **XQuartz** | Recommended (for native windows) | `brew install --cask xquartz` or the installer from <https://www.xquartz.org>, then **log out and back in** |
| **Homebrew** | Optional (makes the installs above one-liners) | From <https://brew.sh>: `/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"` |

Choosing a container engine (all three work with this project; you only need one):

| | **OrbStack** (recommended) | **Docker Desktop** | **Colima** |
|---|---|---|---|
| Runs on | macOS 14+, Intel and Apple Silicon | Recent macOS, Intel and Apple Silicon | Older macOS too |
| Memory use | Takes memory as needed and gives it back to macOS | Fixed allocation; on Apple Silicon, *Docker VMM* gives unused memory back | Fixed allocation, set when it starts |
| Speed reading your Mac folders | Fastest | Good (best with Docker VMM) | Generally slower |
| Intel-only images on Apple Silicon | Fast (Rosetta) | Fast with Apple's virtualization; slow with Docker VMM | Emulated by default (slow) |
| Licence | Free for personal use. Work use, **including universities and non-profits**, needs a paid licence or a free **education licence** (request at <https://orbstack.dev>, subject to approval). New installs get a 30-day trial. | Free for personal use, education and small businesses | Free, open source |
| Install | `brew install --cask orbstack` | `brew install --cask docker-desktop` | `brew install colima docker` |

If you install more than one, tell the launcher which to use with `./nmrpipe.sh setup --engine=orbstack` (or `docker-desktop` / `colima`). It then always talks to that engine, whichever one other tools are set to use.

### Linux

| What | Required? | How to get it (Ubuntu/Debian; others: <https://docs.docker.com/engine/install/>) |
|---|---|---|
| **64-bit Linux** (x86-64 or ARM64) | Yes | `uname -m` shows `x86_64` or `aarch64` |
| **Docker Engine** | Yes | Docker's official repository (commands below), or your distribution's `docker.io` package |
| **Permission to use Docker** | Yes | `sudo usermod -aG docker $USER`, then log out and back in. Note that the `docker` group grants root-level privileges on that computer. |
| **A desktop session** plus `xauth` and `xset` | Recommended (native windows) | `sudo apt install xauth x11-xserver-utils` (usually already present). Wayland desktops work through XWayland. Over plain SSH, the browser desktop is used instead. |

### Windows

Not directly supported. The image runs under Docker Desktop for Windows, and the browser desktop works. To use the terminal commands, run the launcher inside a WSL2 Ubuntu terminal and follow the Linux instructions there. Native windows through WSLg are untested.

## Installation

### Step 1: Get the project and check your system

```bash
cd ~/Downloads                 # wherever you saved the zip
unzip nmrpipe-docker.zip
cd nmrpipe-docker
chmod +x nmrpipe.sh
./nmrpipe.sh setup             # reports what's present, missing, or worth knowing
```

Each line is marked `[ok]`, `[missing]` (must be fixed) or `[note]` (optional or informational), with the fix underneath. Then either run `./nmrpipe.sh setup --install` to let it install what's missing (it asks before each step and uses `brew` or `sudo apt`), or do it by hand following Step 2.

### Step 2: Install the requirements

#### macOS with OrbStack (recommended)

```bash
brew install --cask orbstack                    # or download from https://orbstack.dev
open -a OrbStack                                # first launch: accept the prompts
./nmrpipe.sh setup --engine=orbstack --memory=16
```

- **First launch:** OrbStack asks for permission to install its command-line tools (`docker`, `orb`) into `/usr/local/bin`; allow it. It also offers to migrate data from Docker Desktop, which you can skip.
- **Memory:** OrbStack caps memory at 8 GB by default, which is enough for most 2D/3D work. `--memory=16` raises the cap for large 3D/4D processing; leave it out to keep the default.
- **Licence:** for work use, request the education licence (see the table above).

#### macOS with Docker Desktop

```bash
brew install --cask docker-desktop              # or download from docker.com
open -a Docker                                  # first launch: accept the terms
./nmrpipe.sh setup --engine=docker-desktop
```

- **Apple Silicon:** select *Settings → General → Virtual Machine Manager → Docker VMM*, then *Apply & restart*. It needs at least 4 GB in *Settings → Resources*.
- **Memory:** *Settings → Resources → Memory limit*; the default is half your Mac's memory.

#### macOS with Colima (older Macs, or if you prefer free software)

```bash
brew install colima docker
colima start --cpu 4 --memory 8                 # adjust to your Mac
./nmrpipe.sh setup --engine=colima
```

#### XQuartz (all Mac engines)

```bash
brew install --cask xquartz                     # or https://www.xquartz.org
```

**Log out of macOS and back in** afterwards. Everything else is configured automatically the first time you open a GUI program; see [GUI programs](#nmrdraw-bruker-and-other-gui-programs).

#### Ubuntu / Debian

Docker Engine from Docker's official repository (these are Docker's own instructions):

```bash
sudo apt update
sudo apt install ca-certificates curl
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc
sudo tee /etc/apt/sources.list.d/docker.sources <<EOT
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $(. /etc/os-release && echo "${UBUNTU_CODENAME:-$VERSION_CODENAME}")
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOT
sudo apt update
sudo apt install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
```

- **On Debian:** replace `ubuntu` with `debian` in both URLs, and the `Suites:` line with `$(. /etc/os-release && echo "$VERSION_CODENAME")`.
- **If the second `apt update` fails** because Docker doesn't publish packages for your release (this happens with some non-LTS releases): install Ubuntu's own package instead (`sudo apt install docker.io`), or change `Suites:` to the latest LTS name (e.g. `noble`).
- **If you previously installed unofficial Docker packages** such as `docker.io`, `podman-docker` or `containerd`, Docker recommends removing them before using its repository.

Then start Docker, allow your account to use it, and add the X utilities:

```bash
sudo systemctl enable --now docker              # start now and at every boot
sudo usermod -aG docker $USER                   # then log out and back in
sudo apt install xauth x11-xserver-utils        # for native windows (often already installed)
docker run hello-world                          # check: prints "Hello from Docker!"
```

### Step 3: Download NMRPipe

```bash
./nmrpipe.sh download            # required files, plus DYNAMO
./nmrpipe.sh download --extras   # also TALOS-N and SMILE (NUS reconstruction), recommended
```

The files come from NIST IBBR's official site. The script resumes interrupted downloads, retries dropped connections, and checks each archive. Rerun it if it stops; finished files are skipped. Please respect IBBR's terms: don't redistribute the downloaded files.

### Step 4: Build the image

```bash
./nmrpipe.sh build               # 5–15 minutes the first time
./nmrpipe.sh doctor              # checks programs and libraries inside the image; should end with "RESULT: OK"
```

On Apple Silicon this builds a native ARM image. If IBBR's experimental ARM build misbehaves, see [Apple Silicon vs Intel](#apple-silicon-vs-intel).

### Step 5: Make the commands available in your terminal

```bash
./nmrpipe.sh install-commands    # for you
# or, on a shared computer, once for everyone:
./nmrpipe.sh install-system      # see "Shared computers"
```

Then **open a new terminal window**.

### Step 6: First use

```bash
cd ~/NMRData/hsqc_298K           # any folder with your spectra
bruker                           # conversion GUI; writes fid.com into this folder
nmr ./fid.com                    # convert
nmr ./nmrproc.com                # process (runs the whole script inside the container)
nmrDraw                          # view
```

The first command starts the container in the background, which takes a few seconds; later commands start instantly. The first GUI program also sets up XQuartz on a Mac. If XQuartz was already running at that point, you'll be asked to quit it once (Cmd-Q) and run the command again.

## Using NMRPipe from the terminal

`install-commands` (or `install-system`) puts a small command on your computer for every program and script that NMRPipe provides (`nmrPipe`, `bruk2pipe`, `var2pipe`, `showhdr`, `basicFT2.com`, `nmrDraw`, …). Each one runs the real program inside the container, **in the folder you're in**, with your arguments, input and output passed through. Pipes, redirection and exit codes work as usual.

How this works:

- **Work from any folder.** Run commands wherever your spectra are: the folder you're in is what the program sees. Folders appear inside the container **at the same path** as on your computer. So absolute paths, relative paths (including `../other_expt/test.fid`) and `~/...` all work unchanged.
- The first NMRPipe command starts the container in the background. It takes a few seconds and the container stays running, so later commands start instantly. `nmrpipe-docker stop` stops it.

#### Which folders the container can see

- **Always shared:** your home folder plus `/Volumes` on a Mac, which covers external disks and mounted network shares. On Linux it's your home folder plus `/mnt` and `/media`.
- **Anywhere else** (e.g. `/data/nmr/...` on a lab machine): it still just works. Docker can't add a folder to a container that's already running, and restarting it would close open NMRDraw windows and stop any processing running in other terminals. So the first time you work in such a place:
  - that command runs in a short-lived extra container with the folder attached (about a second slower)
  - the launcher remembers the disk or top-level folder it's on (e.g. `/data`), so neighbouring folders work too
  - from the next `nmrpipe-docker restart` that folder is shared directly and full speed returns

  A one-line note tells you when this happens.
- **Never shared:** system folders such as `/usr`, `/etc` or `/opt` itself. They would hide the container's own files, so you get a clear error instead.
- **To manage this yourself:** `nmrpipe-docker share [DIR]` adds a folder ahead of time, `nmrpipe-docker unshare DIR` forgets one, and `nmrpipe-docker status` shows what's shared and remembered.
- The commands are added at the **end** of your PATH. If a name already exists on your computer, the existing command wins, and install-commands lists any such names. You can reach the NMRPipe version with `nmr NAME`.

### The `nmr` command

| You type | What happens |
|---|---|
| `nmr` | Opens an interactive C shell in the container, in the current folder |
| `nmr ./nmrproc.com` | Runs a script inside the container |
| `nmr -c 'nmrPipe -in a.fid \| nmrPipe -fn FT \| nmrPipe -out a.ft1'` | Runs a whole pipeline inside the container |
| `nmr anyprogram args…` | Runs any program from the container in the current folder |

**Speed tip for big data:** in a pipeline typed in your own terminal, like `nmrPipe -in test.fid | nmrPipe -fn FT | ...`, each stage runs as a separate command, so the spectrum passes in and out of the container at every `|`. That's fine for 1D and 2D data. For large 3D/4D processing, run the whole script or pipeline inside the container with `nmr ./script.com` or `nmr -c '...'`, which keeps all the data inside.

Running `./nmrproc.com` directly also works if your computer has a C shell (macOS does), with each `nmrPipe` in the script going to the container, but `nmr ./nmrproc.com` is faster for the same reason.

### NMRDraw, bruker and other GUI programs

GUI programs open as **native windows** when a native display is available, and in the **browser desktop** otherwise:

- **macOS with [XQuartz](https://www.xquartz.org) installed:** windows open through XQuartz. On first use, the launcher:
  - configures XQuartz to accept connections from Docker, plus the window settings IBBR recommends for nmrDraw (focus follows mouse, click-through, focus on new windows)
  - starts XQuartz if it isn't running
  - copies NMRPipe's own X fonts to `~/.nmrpipe-docker/fonts` and adds them to XQuartz's font path; nmrDraw's Lucida/Open Look fonts have to be on the display side

  If XQuartz was already running the first time, you'll be asked to quit it once (Cmd-Q) and run the command again, because that setting only takes effect on restart. macOS may also ask whether XQuartz may accept incoming connections; allow it.
- **Linux desktop:** windows open on your own desktop, as on macOS.
- **Neither:** the program opens in the browser desktop (a tab opens the first time; `nmrpipe-docker open` brings it back).

How each program behaves:
- `nmrDraw` returns to the prompt at once, like `nmrDraw &`.
- `bruker`, `varian`, `jeol`, `nmrWish` and any `*.tcl` script wait until you close the window, then the prompt returns. These can be put in the background with `&` as usual.
- Other programs started with `nmr …` also open native windows once the native display has been set up.

To choose explicitly, set `NMRPIPE_DISPLAY`. Use `x11` for native windows only (with an error if unavailable) or `browser` for the browser desktop only, e.g. `NMRPIPE_DISPLAY=browser nmrDraw`. To treat more programs as GUIs, list them in `NMRPIPE_GUI_COMMANDS`.

Access is controlled by the display's own access cookie. The launcher hands a copy to the container (`~/.nmrpipe-docker/xauth`) instead of opening the display to everyone with `xhost +`. `xhost` is used only for local connections, and only if the display has no cookie.

GUI programs in a folder the running container doesn't have yet also work through the extra container when they open as native windows. For the browser desktop, run `nmrpipe-docker restart` in that folder first; you'll be told so.

## Other commands

After install-commands, `nmrpipe-docker` runs the launcher from anywhere. `./nmrpipe.sh …` in the project folder still works.

| Command | What it does |
|---|---|
| `./nmrpipe.sh setup [--install]` | Checks (and optionally installs) the requirements; `--engine=…` picks the Mac engine, `--memory=GB` sets OrbStack's memory cap |
| `nmrpipe-docker start [DIR]` | Starts the browser desktop. NMRDraw and a C-shell terminal open automatically, in `DIR` or the current folder. |
| `nmrpipe-docker share [DIR]` / `unshare DIR` | Shares a folder outside the usual places (default: current folder), or forgets it |
| `nmrpipe-docker stop` / `restart` | Stops or restarts the container |
| `nmrpipe-docker open` | Reopens the desktop in the browser |
| `nmrpipe-docker status` / `logs` | Shows the image, container and shared folders, or the container log |
| `nmrpipe-docker doctor` | Checks the installation: programs, shared libraries and type |
| `nmrpipe-docker x11 [DIR]` | Opens an NMRPipe C-shell terminal as a native window (XQuartz), in `DIR` or the current folder |
| `nmrpipe-docker update [--check]` | Installs a new NMRPipe release from IBBR, with automatic rollback if it fails; `--check` only reports. See [Updating NMRPipe](#updating-nmrpipe). |
| `nmrpipe-docker update --self` | Updates this project itself, if its folder is a git checkout |
| `nmrpipe-docker uninstall [--all]` | Removes everything this project installed, asking about each part. See [Uninstalling](#uninstalling). |
| `nmrpipe-docker uninstall-commands` | Removes only the terminal commands and the PATH entry |

In the browser desktop, right-click the background for a menu with NMRDraw, a new terminal and the self-check.

## Settings

Set these as environment variables before a command, e.g. `GEOMETRY=2560x1440 ./nmrpipe.sh start`. Permanent personal choices live in `~/.nmrpipe-docker/config`, which `setup` and `install-commands` maintain; system-wide defaults live in `/etc/nmrpipe-docker.conf`.

| Variable | Default | Meaning |
|---|---|---|
| `NMRPIPE_ENGINE` | `auto` | Mac container engine: `orbstack`, `docker-desktop`, `colima` (set by `setup --engine=…`). The launcher then always uses that engine, whatever the global `docker context` is. |
| `NMRPIPE_START_ENGINE` | `1` | Start the Mac engine automatically when a command needs it. Set to `0` to get an error instead. |
| `NMRPIPE_UPDATE_CHECK` | `1` | Weekly background check for new NMRPipe releases. Set to `0` to turn it off. |
| `NMRPIPE_UPDATE_CHECK_DAYS` | `7` | Days between those checks |
| `NMRPIPE_DISPLAY` | `auto` | Where GUIs open: `auto` (native if possible, else browser), `x11` or `browser` |
| `NMRPIPE_GUI_COMMANDS` | — | Extra program names to treat as GUIs (space-separated) |
| `XQ_HOST` | tried automatically | How the container reaches XQuartz. `host.docker.internal`, `host.lima.internal` (Colima) and `host.orb.internal` are tried in turn; set this to force one. |
| `NMRPIPE_MOUNTS` | `$HOME:/Volumes` (Linux: `$HOME:/mnt:/media`) | Folders always shared with the container at the same path, separated by `:`. Folders used elsewhere are added automatically (see above). To change the base set permanently, set it before `install-commands`. |
| `GEOMETRY` | `1680x1050` | Size of the virtual desktop |
| `VNC_PASSWORD` | `nmrpipe` | Password for the browser and VNC connection |
| `NOVNC_PORT` / `VNC_PORT` | chosen automatically | Ports for the browser desktop and VNC. Free ports are picked so several users can run at once; `nmrpipe-docker status` shows them. Set these to fix them instead. Both are reachable from this computer only. |
| `AUTOSTART_NMRDRAW` | `1` | Open NMRDraw when the desktop starts |
| `PLATFORM` | auto | `linux/arm64` or `linux/amd64` (see below) |
| `NMR_TYPE` | `auto` | NMRPipe build to install, e.g. `linux235_64` or `linux235_arm64` |
| `INSTALL_MSFONTS` | `1` | Set to `0` to skip the Microsoft core fonts |

The ports are only reachable from your own Mac, so the default password is mainly there because macOS Screen Sharing refuses to connect without one. To use Screen Sharing, choose Finder → Go → Connect to Server and enter the `vnc://` address shown by `nmrpipe-docker status`.

## Apple Silicon vs Intel

- **Apple Silicon (M1–M4):** by default the image builds natively for ARM and installs IBBR's `linux235_arm64` NMRPipe build. This is the fastest option. IBBR labels its ARM Linux build experimental. If something misbehaves, use the Intel build instead:
  ```bash
  PLATFORM=linux/amd64 ./nmrpipe.sh build
  PLATFORM=linux/amd64 ./nmrpipe.sh start
  ```
  The Intel build runs under emulation, so expect it to be slower. On Intel Linux, nmrDraw is a 32-bit program, which may run more slowly still. OrbStack runs Intel images through Rosetta (its `rosetta` setting). In Docker Desktop, *Settings → General → Use Rosetta* helps, but Docker VMM doesn't support Rosetta yet, so Intel images are slow there.
- **Intel Macs:** the image builds for `linux/amd64` with the `linux235_64` build, including the 32-bit libraries nmrDraw needs.

Once you set `PLATFORM`, use the same value for every command. `install-commands` remembers it (and `NMRPIPE_MOUNTS`) in `~/.nmrpipe-docker/config`.

## Troubleshooting

- **`download` is interrupted or very slow:** run `./nmrpipe.sh download` again. It resumes partial files and skips ones already checked, and it retries dropped connections itself (up to 5 times). Downloaded files are never deleted. If one can't be read as an archive, it's kept, and its size and checksum are printed so you can compare them with the IBBR page. You can also download the files yourself with `curl` from <https://www.ibbr.umd.edu/nmrpipe/install.html> into `nmrpipe_files/`. Keep the file names exactly as they are, and don't download through Safari, which may decompress them.
- **The build fails at the install step:** the log above the error shows `install.com`'s output. Try the other build type, e.g. `NMR_TYPE=linux212_64 PLATFORM=linux/amd64 ./nmrpipe.sh build`.
- **nmrDraw shows wrong or missing text, or won't start:** run `./nmrpipe.sh doctor`, which lists any missing shared libraries. Desktop logs are in `/tmp/nmr-desktop-<your user ID>/log/` inside the container (`nmr`, then look there).
- **Start by running `./nmrpipe.sh setup`:** most problems with Docker, OrbStack or XQuartz show up there as `[missing]`, with the fix underneath.
- **Commands do nothing, and OrbStack or Docker Desktop shows the container as *paused*:** a paused container can't run commands. The launcher now resumes it automatically ("The NMRPipe container was paused; resumed it."). With an older copy of the launcher, press *Start/Resume* in the app or run `docker unpause nmrpipe-$USER`.
- **"OrbStack/Docker Desktop is not running" or "did not start" (Mac):** the launcher starts the engine automatically. If that fails, open the app from Applications once and look for a prompt or error (first launches ask you to accept terms or allow command-line tools).
- **"The docker command was not found" (Mac):** the engine's command-line tools aren't on your PATH yet. Open a new terminal. For OrbStack, allow the command-line tools when the app asks (it adds `~/.orbstack/bin`). The launcher also looks in the usual places by itself.
- **Several engines installed and the wrong one is used:** `./nmrpipe.sh setup --engine=orbstack` (or `docker-desktop`/`colima`) pins the launcher to one. Other tools keep following the global `docker context`.
- **"Your account isn't allowed to use Docker" (Linux):** an administrator must add you to the `docker` group, and you must log out and back in. `./nmrpipe.sh setup` tells you which of the two is missing.
- **`command not found` after install-commands:** open a new Terminal window. The PATH entry is added to `~/.zshrc`, `~/.bash_profile` or `~/.tcshrc`/`~/.cshrc`, depending on your shell.
- **Commands are a little slower in some folder:** the folder is outside the shared set and is being handled by a short-lived extra container. Run `nmrpipe-docker restart` once (it's already remembered) and full speed returns.
- **"Docker could not attach …" on a Mac:** Docker Desktop (and Docker VMM) can only reach folders under `/Users`, `/Volumes`, `/private` and `/tmp` unless you add others in *Settings → Resources → File sharing*. OrbStack has no such list.
- **GUI opens in the browser instead of XQuartz:** the line printed before it says why, e.g. XQuartz not installed or needing a restart. If the container can't reach XQuartz, check *XQuartz → Settings → Security → Allow connections from network clients*.
- **A GUI window doesn't appear or closes at once:** run `nmr cat /tmp/nmrpipe-gui.log` to see its messages.
- **Small or blurry windows on a Retina display:** XQuartz draws at standard resolution. NMRDraw's own zoom controls help; the browser desktop with a larger `GEOMETRY` is the alternative.
- **Keyboard focus:** the desktop uses focus-follows-mouse, as nmrDraw expects, so move the pointer over the window you want to type into.
- **An update was rolled back:** the messages above the rollback say whether the download, the build or the check failed. You're still on the previous, working version. Try `nmrpipe-docker update` again later (IBBR sometimes fixes a release within days), or inspect `nmrpipe_files/*.failed` and the `nmrpipe:failed` image.
- **Optional extras:** `./nmrpipe.sh download --extras` also fetches TALOS-N (`talos_nmrPipe.tZ`) and SMILE NUS reconstruction (`plugin.smile.tZ`). Rebuild afterwards.

## Shared computers: installing for all users

On a lab workstation or shared Mac, an administrator can install once for everyone:

```bash
./nmrpipe.sh download && ./nmrpipe.sh build    # as before, once
./nmrpipe.sh install-system                    # asks for the administrator password
```

This copies the setup to `/opt/nmrpipe-docker` and puts `nmrPipe`, `bruk2pipe`, `nmrDraw`, … plus `nmr` and `nmrpipe-docker` in `/usr/local/bin`, which is on everyone's PATH. Users need no setup of their own and just run NMRPipe commands in their folders. Any NMRPipe name that already belongs to a system command is skipped (and listed), so nothing on the system is shadowed; those remain available as `nmr NAME`. Shared defaults go in `/etc/nmrpipe-docker.conf`. `sudo` isn't needed per user, and `uninstall-system` removes everything again.

How several users coexist:
- **Separate containers:** each user gets their own container (`nmrpipe-<username>`) on automatically chosen ports, so people never interfere. `nmrpipe-docker stop` only stops your own.
- **Your own permissions:** containers run as the user who started them, with their groups and file-creation mask (umask). Output files belong to you, private home folders work, and shared lab folders behave exactly as in a normal terminal (e.g. group-writable with umask 002).
- **Personal settings stay personal:** remembered folders, display settings and fonts live in each user's own `~/.nmrpipe-docker`.

Platform differences:
- **Linux:** one Docker installation serves everyone, so the image is built once and shared. Each user needs permission to use Docker, usually by being in the `docker` group (`sudo usermod -aG docker USERNAME`, then log out and in). **Be aware that the `docker` group effectively grants administrator rights on that computer**, so only add people you'd trust with `sudo`. Users without access get a clear message telling them what to ask for.
- **macOS:** each user runs their own Docker Desktop (or OrbStack), with their own image store. So `install-system` also saves the built image as `/opt/nmrpipe-docker/nmrpipe-image.tar.gz`, and each user's Docker loads it automatically on first use (about a minute) instead of building it. Use `--no-image-archive` to skip this, or `--image-archive` to also do it on Linux (e.g. for rootless Docker).
- **Moving the image to another computer:** `nmrpipe-docker export-image FILE` saves it; `docker load -i FILE` loads it. Remember that NMRPipe mustn't be redistributed outside your group without the authors' permission.

## Updating NMRPipe

### Finding out about a new release

About once a week, the launcher quietly asks IBBR's server whether any of the files you downloaded has changed. It compares each file's size with your copy; a new release almost always changes the size, and the dates the server reports aren't relied on. This runs in the background the first time you use a launcher command or open an `nmr` shell, so it never slows anything down. When a release is waiting, the next such command shows one line:

```
==> A new NMRPipe release is available from IBBR (changed: NMRPipeX.tZ). Update with: nmrpipe-docker update
```

The notice only appears in an interactive terminal, never inside scripts or pipelines. To check yourself at any time:

```bash
nmrpipe-docker update --check
```

This lists every file as up to date or new, with the server's date. For scripts, its exit code is `0` when up to date, `2` when an update is available, and `1` when the server couldn't be reached. Set `NMRPIPE_UPDATE_CHECK=0` to turn the weekly check off, or `NMRPIPE_UPDATE_CHECK_DAYS` to change the interval.

### Installing it

```bash
nmrpipe-docker update            # shows what changed, asks, then updates
nmrpipe-docker update --yes      # same, without asking (e.g. from a scheduled job)
```

What happens:

1. **Only the changed files are downloaded** (with the usual resuming and checks). Your previous files are kept aside until the end.
2. **The image is rebuilt**, and your current image is kept as `nmrpipe:previous` in the meantime.
3. **The new image is checked** with `doctor`.
4. **If the build or the check fails, everything is put back automatically:** previous image, previous files. You stay on the version that worked. The new files (`*.failed`) and image (`nmrpipe:failed`) are kept for inspection, and cleared by the next successful update.
5. **On success:** the old image is removed to free disk space (`--keep-previous` keeps it), your terminal commands are refreshed, and you're offered a restart of your running container. A restart closes open NMRPipe windows; otherwise it switches to the new version at your next `nmrpipe-docker restart`.

Other options:
- `update --force` downloads and rebuilds everything even if nothing changed, e.g. after a damaged download.
- If an update is interrupted (lost connection, closed laptop), just run `nmrpipe-docker update` again; it carries on where it stopped.

**Shared computers:** run `update` from the administrator's copy (the one that has the downloaded files), then run `./nmrpipe.sh install-system` again. That refreshes the shared commands and, on Macs, the shared image file. On Linux every user's next container uses the new image; containers already running switch after `nmrpipe-docker restart`.

### Updating this project (nmrpipe-docker itself)

If you keep the project folder as a git checkout (for example, cloned from your lab's GitHub), `nmrpipe-docker update --self` pulls the latest version. Otherwise, replace the folder's files with the new version: `nmrpipe_files/` and your settings are kept. Then run `./nmrpipe.sh install-commands` (or `install-system`) again.

## Uninstalling

```bash
./nmrpipe.sh uninstall           # asks about each part
./nmrpipe.sh uninstall --all --yes   # removes everything without asking
```

What each part involves:
- **Always removed:** your running NMRPipe containers are stopped, and your terminal commands and PATH entry are removed.
- **Asked first** (`--all` includes them all):
  - the NMRPipe Docker image, which frees several GB; on Linux, other users of the computer share it
  - the downloaded files in `nmrpipe_files/`
  - your settings in `~/.nmrpipe-docker`

  Anything you keep is listed at the end.
- **Shared installation:** an administrator adds `--system` to also remove it.
- **Never touched:** your spectra and data folders.
- **Left for you:** the project folder itself (delete it when you're done), and XQuartz, OrbStack, Docker Desktop, Colima or Docker Engine, which other software may use. Remove those like any other application (on a Mac, e.g. `brew uninstall --cask xquartz orbstack`).

## Licensing

NMRPipe is free software from NIST IBBR (Frank Delaglio et al.), provided as-is. This project doesn't include or redistribute NMRPipe. `./nmrpipe.sh download` fetches it from the official site onto your Mac, and the image you build stays on your machine. Don't push the built image to a public registry. The IBBR terms ask that the software not be redistributed without the authors' permission.

If you use NMRPipe, please cite: Delaglio F. et al., *J. Biomol. NMR* 6, 277–293 (1995).

## How it works

- `Dockerfile`: Ubuntu 22.04 (the system IBBR builds its current Linux versions on), plus `tcsh`, the X11 libraries and fonts nmrDraw needs, and Xvfb + fluxbox + x11vnc + noVNC for the browser desktop. The official NMRPipe files are bind-mounted only during the install step, so the large tarballs never end up in an image layer.
- `container/install-nmrpipe.sh`: runs IBBR's `install.com` non-interactively. It then records the environment that `nmrInit.<type>.com` sets up, so NMRPipe works from bash and `docker exec` as well as from the C shell.
- `container/start-desktop.sh`: starts the virtual display, loads NMRPipe's fonts, and starts the window manager, VNC/noVNC and the first windows.
- Container engine: on a Mac the launcher detects OrbStack, Docker Desktop or Colima, pins itself to the chosen one through its Docker context (`orbstack`, `desktop-linux`, `colima`), and starts it when needed. On Linux it uses Docker Engine directly.
- `nmrpipe.sh`: the launcher you run (on Mac or Linux). It works with macOS's built-in bash 3.2. `install-commands` symlinks every NMRPipe command name to this one script. When called under an NMRPipe name, it runs `docker exec` into the running container with the same name, folder and arguments, attaching a terminal only when you're actually in one, so binary data can be piped through safely.
- `container/nmr-exec`: loads the NMRPipe environment and runs the requested command; that's what `docker exec` calls.
- Native windows: on macOS the container connects to XQuartz over the network, at the address your engine uses for the Mac (e.g. `host.docker.internal:0`). On Linux, the desktop's X socket is shared into the container when it starts. Either way, the display's access cookie is passed in through `~/.nmrpipe-docker/xauth`. The container's own virtual display (for the browser desktop) is `:99`, so it never clashes with yours.
