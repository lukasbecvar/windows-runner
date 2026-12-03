# windows-runner
A portable, self-contained runtime for running x86_64 (and 32-bit) Windows
programs on Linux. One directory, one executable, no system Wine, no fixed
installation path.
```bash
./wine ~/Downloads/application.exe --some-argument
```
The runtime is based on **GE-Proton** (Wine 11 + DXVK + VKD3D-Proton +
dxvk-nvapi + per-game fixes). It runs inside a **bubblewrap** sandbox whose
userspace is a bundled **Debian 13 (trixie)** root filesystem, so nothing is
taken from the host distribution except the kernel, the display/audio sockets
and — for NVIDIA only — the GPU driver's userspace libraries.
---

## Contents
1. [Requirements](#requirements)
2. [Build](#build)
   - [Release archive and installation](#release-archive-and-installation)
3. [Usage](#usage)
4. [Relocation](#relocation)
5. [Architecture](#architecture)
6. [Graphics](#graphics)
7. [Windows components](#windows-components)
8. [Configuration](#configuration)
9. [Security](#security)
10. [Tests](#tests)
11. [Troubleshooting](#troubleshooting)
12. [Known limitations](#known-limitations)
13. [Licensing](#licensing)
---

## Requirements
### To run (target machine)
| Requirement | Notes |
|---|---|
| Linux x86_64, unprivileged user namespaces | default on Ubuntu, Debian, Fedora, Arch |
| `bwrap` (package `bubblewrap`) | use the distribution's package: on Ubuntu it ships the AppArmor profile that allows it to create user namespaces |
| X11 or Wayland session | Wayland via XWayland by default |
| PipeWire (pulse) or PulseAudio | optional, for sound |
| GPU | NVIDIA proprietary driver, any Mesa-supported AMD/Intel GPU, or none (CPU rendering) |
| POSIX filesystem for the project directory | ext4, btrfs, xfs, … — **not** NTFS/exFAT/FAT (the prefix needs symlinks and Unix sockets) |
Nothing else: no Wine, no Steam, no Proton, no Vulkan or Mesa packages, no root.

### To build
`mmdebstrap`, `uidmap` (newuidmap/newgidmap), `debian-archive-keyring`,
`bubblewrap`, `curl`, `tar`, `zstd`, `xz-utils`, `python3`, and about 6 GB of
free space. On Ubuntu/Debian:
```bash
sudo apt install mmdebstrap uidmap debian-archive-keyring bubblewrap curl zstd xz-utils python3
```
Root is only needed for installing these packages; the build itself runs as a
normal user.

## Build
```bash
cd windows-runner
build/package.sh                     # everything, idempotent, ends with the test suite
build/package.sh --with-dotnet48     # additionally .NET Framework 4.8 (optional)
```
Individual steps (each can be re-run; `--force` rebuilds):
| Script | What it does |
|---|---|
| `build/build-rootfs.sh` | Debian trixie userspace in `runtime/rootfs` via `mmdebstrap --mode=unshare`; packages verified by apt signatures; Mesa from trixie-backports |
| `build/build-wine.sh` | downloads GE-Proton, verifies its SHA-512, installs it into `runtime/wine` |
| `build/install-components.sh` | VC++ runtimes and core fonts into the prefix (see [Windows components](#windows-components)) |
| `build/write-manifest.sh` | writes `runtime/manifest.json` (exact versions of everything bundled) |
| `build/build-tests.sh` | compiles the Windows test programs with a MinGW toolchain kept in `build/toolchain` (never part of the runtime) |
| `build/release.sh` | builds a clean installable archive (see below) |
Pinned versions and checksums are in `build/versions.sh`. Downloads are cached
in `build/downloads/` (Microsoft installers in `build/downloads/winetricks/`).

### Release archive and installation
```bash
build/release.sh                 # -> build/release/windows-runner-<version>-x86_64.tar.zst (+ .sha256)
build/release.sh --no-dotnet48   # without .NET Framework 4.8
```
The release is assembled in a separate staging directory with a **fresh
prefix**, so nothing from the working copy (settings and saves of programs you
ran, logs, shader caches) is included. It contains the runtime, a prefix with
VC++ 2008–2022 (x64 + x86), Microsoft core fonts, .NET Framework 4.8 and
Windows 10 as the reported version, the build scripts and the test suite. The
staged runner is tested before it is packed.
Installing on a machine (no root needed, any location):
```bash
tar -xf windows-runner-0.1.0-x86_64.tar.zst -C ~/Apps
~/Apps/windows-runner/install.sh            # checks bwrap, user namespaces, filesystem, GPU, audio
~/Apps/windows-runner/install.sh --link     # optional: ~/.local/bin/winrun -> the runner
winrun ~/Downloads/app.exe
```
From a git clone instead of an archive, the same script sets everything up:

```bash
git clone <repo> windows-runner && cd windows-runner
./install.sh --link      # downloads and builds what git does not contain:
                         # Debian rootfs, GE-Proton, prefix with VC++, fonts, .NET 4.8
```

It asks before installing the build tools with `sudo apt-get` (`--yes` skips
the question; on non-apt systems it prints the package list), downloads about
1.5 GB and takes about 15 minutes. `--no-dotnet48` leaves out .NET. Running
it again only completes what is missing. On an unpacked archive it skips all
of this and only checks the host.

Updating: unpack the new archive elsewhere, or keep your `prefix/` and replace
everything else. Uninstalling: `install.sh --unlink`, then delete the
directory.

### Git
Only sources are tracked (`wine`, `install.sh`, `scripts/`, `build/*.sh`,
`config/`, `tests/src`, `tests/run-tests.sh`, `README.MD`, `LICENSE`). The runtime,
prefix, logs, caches, downloads, toolchain and release archives are ignored
(`.gitignore`); `build/package.sh` or `build/release.sh` recreate them.

## Usage
```bash
./wine ~/Downloads/setup.exe                      # absolute or relative paths
./wine "./My Game/Game.exe" -windowed             # arguments are passed unchanged
./wine installer.msi                              # .msi/.bat/.lnk are opened with "start"
./wine winecfg                                    # Wine tools: winecfg, regedit, cmd, taskmgr, control, uninstaller
/path/to/windows-runner/wine app.exe              # from any directory; a symlink to ./wine also works
```
The program runs in the **current directory** (use `--runner-workdir=exe` for
programs that expect to be started from their own folder). The exit status of
the program is returned.
Runner options go **before** the program:
| Option | |
|---|---|
| `--runner-debug` | verbose Wine/DXVK/VKD3D logging, mirrored to the terminal |
| `--runner-gpu=auto\|nvidia\|mesa\|cpu` | force a graphics path |
| `--runner-workdir=caller\|exe` | working directory |
| `--runner-gameid=umu-NNN` | enable Proton's per-game fixes for a known game ([umu database](https://github.com/Open-Wine-Components/umu-database)) |
| `--runner-info` | runtime, GPU, Vulkan and OpenGL diagnostics |
| `--runner-init` | create/upgrade the prefix |
| `--runner-kill` | stop everything running in the prefix |
| `--runner-winetricks VERB…` | run the bundled winetricks (e.g. `-q d3dx9`) |
| `--runner-shell [CMD]` | shell inside the sandbox (debugging) |
Exit codes of the launcher itself: `125` runtime/sandbox problem, `127` file not found, `130` interrupted.
Each run writes `logs/<date>-<time>-<pid>-<program>.log` (the newest 50 are
kept). The terminal shows a one-line summary and, if the program fails, the
last errors from the log.
Environment variables `WINEDEBUG`, `WINEDLLOVERRIDES`, `DXVK_*`, `VKD3D_*`,
`PROTON_*`, `MANGOHUD*`, `SDL_*`, `__GL_*`, `__NV_*` and locale variables are
passed into the sandbox; everything else is not.

## Relocation
The launcher resolves its own physical location (`readlink -f`, so symlinks
to it work) and derives every path from it. Inside the sandbox all paths are
fixed (`/run/runner/...`), so nothing stored in the prefix or the
configuration depends on where the directory lives.
To move or copy the runtime, move or copy the whole directory, e.g.
```bash
mv ~/projects/windows-runner /mnt/storage/
cp -a --reflink=auto windows-runner "/media/disk/my runtimes/"
```
and keep using `<new place>/wine`. No reconfiguration. Copy with a tool that
preserves symlinks (`cp -a`, `rsync -a`, `tar`).
For installing on other machines use the release archive (`build/release.sh`,
see [Release archive and installation](#release-archive-and-installation)).

## Architecture
```
./wine (bash launcher, host side)
  ├─ finds project root, reads config/runner.toml
  ├─ detects GPU (scripts/lib/gpu.sh), builds bwrap arguments (scripts/lib/sandbox.sh)
  ├─ maps the EXE, its folder and the current directory into the sandbox
  └─ bwrap ─────────────────────────────────────────────────────────────────────┐
       /usr /etc /var        ← runtime/rootfs (read-only, Debian 13)            │
       /run/runner           ← project (runtime/, scripts/, config/ read-only;  │
                                prefix/, logs/, cache/, data/ writable)         │
       /tmp                  ← project tmp/ (shared → one wineserver per prefix)│
       /dev/shm              ← private per-runner dir on host /dev/shm (fsync)   │
       /run/runner-host      ← generated Vulkan/EGL ICD files + NVIDIA libs     │
       /run/user/UID         ← only X11 auth, Wayland, Pulse/PipeWire sockets   │
       $HOME, /mnt, /media, /run/media, /drives, /srv, /data ← same paths       │
       scripts/runner-entry.sh → python3 proton run "Z:\path\app.exe" args      │
  ◄─ exit status ───────────────────────────────────────────────────────────────┘
```
* **Prefix:** `prefix/` is a Proton compat-data directory (`prefix/pfx` is the
  Wine prefix). Proton creates it on first use from its template and upgrades
  it only when the backend version changes. Built-in Windows DLLs are links to
  `/run/runner/runtime/...`, a path that is constant inside the sandbox. The
  Windows user is `steamuser`; user folders are real directories, not links
  to the host home.
* **WoW64:** Wine runs in "new WoW64" mode (`WINEARCH=wow64`): 32-bit Windows
  programs run through the 64-bit Unix side, so the runtime contains no i386
  Linux libraries.
* **Concurrency:** all launches share `tmp/` and the same `/dev/shm`
  directory, so a second program joins the running wineserver instead of
  starting a competing one. Proton serialises prefix creation/upgrade with its
  own lock (`prefix/pfx.lock`). Launchers hold a shared lock on
  `tmp/.instances.lock`; stale mount points are cleaned up only when no other
  instance and no wineserver are running.
* **No Steam:** Proton is started in its umu mode (`UMU_ID`, `STORE=none`).
  `.exe` files are started directly by Wine, which keeps console output and the
  exit status. `launcher = "umu"` in the config uses Proton's `umu.exe` wrapper
  instead (closer to how Steam starts games, but console output is lost).

## Graphics
| GPU | How | Status |
|---|---|---|
| NVIDIA (proprietary driver) | host driver userspace (`libGLX_nvidia`, `libnvidia-*`, `libcuda`, `nvngx.dll`, …) bind-mounted into `/run/runner-host/lib`; version must match the loaded kernel module, checked at start | tested: RTX 4060 Laptop, driver 595.112.07 |
| AMD / Intel | bundled Mesa 26.1 (RADV, ANV, radeonsi, iris) through `/dev/dri` | not tested on hardware |
| none / unsupported | bundled lavapipe (Vulkan) and llvmpipe (OpenGL) on the CPU | tested; slow, fine for 2D/office programs |
* Direct3D 8/9/10/11 → DXVK 3.2, Direct3D 12 → VKD3D-Proton 3.1, OpenGL → host
  NVIDIA or bundled Mesa, DirectDraw → D7VK/wined3d.
* When a real GPU is present, the software Vulkan driver (lavapipe) is hidden
  from programs (`VK_LOADER_DRIVERS_DISABLE`), because some engines pick any
  Vulkan device instead of the best one and would render on the CPU.
  `--runner-gpu=cpu` forces software rendering; `--runner-gpu=mesa` ignores
  NVIDIA.
* No kernel modules or kernel drivers are ever bundled.
* If no Vulkan device is usable, `./wine --runner-info` shows it; Direct3D
  programs then fail to create a device (see the log).

## Windows components
| Component | Source | Where |
|---|---|---|
| Wine Mono 11.3.0, Wine Gecko 2.47.4 | part of GE-Proton | backend |
| DXVK, VKD3D-Proton, dxvk-nvapi | part of GE-Proton | installed into every prefix by Proton |
| Free metric-compatible fonts (Arial, Times New Roman, … replacements; Liberation, DejaVu, Noto) | GE-Proton, Debian | backend, rootfs |
| Visual C++ 2015–2022, 2013, 2012, 2010, 2008 (x64 **and** x86) | Microsoft download servers (`aka.ms`, `download.microsoft.com`), SHA-256 checked by winetricks | `build/install-components.sh` |
| Microsoft core fonts (Arial, Times New Roman, Courier New, Verdana, Georgia, …) | original Microsoft installers via the winetricks mirror, SHA-256 checked | `build/install-components.sh` |
| .NET Framework 4.8 | Microsoft download servers, SHA-256 checked | included in release builds; `build/install-components.sh --with-dotnet48` otherwise. Replaces Wine Mono; the prefix is reset to Windows 10 afterwards |
The x86 Visual C++ runtimes are installed too: many 64-bit programs ship
32-bit installers or helper tools, and the VC++ installers themselves are
32-bit. Add more with `./wine --runner-winetricks -q VERB`.

## Configuration
`config/runner.toml` (comments in the file):
* `[runtime]` sandbox user name, working directory mode, game id, launcher mode, debug, extra environment
* `[graphics] gpu` — auto / nvidia / mesa / cpu
* `[access]` — which host directories programs can see
* `[sandbox]` — bwrap path, gamepads, raw ALSA, D-Bus session bus
* `[logs] keep`
Never put the project's own path into the configuration.

## Security
The sandbox keeps the runtime clean and isolated from the host's libraries; it
is **not** a security boundary against malicious Windows programs with the
default settings:
* The home directory and `/mnt`, `/media`, `/run/media`, `/drives`, `/srv`,
  `/data` are **writable** for Windows programs (so installers and save games
  work). A malicious program can therefore modify or delete your files. Set
  `home_readonly = true`, `home = false` or trim `paths` to restrict this.
  The folder of the started EXE and the current directory are always
  writable.
* Network access is not restricted.
* The X11 socket is shared: X11 programs can read keyboard input and
  screenshots of other X11 windows (an X11 property, not specific to this
  runtime).
* GPU and input devices (`/dev/dri`, `/dev/nvidia*`, `/dev/input`,
  `/dev/hidraw*`) are passed through.
* The D-Bus session bus is **not** exposed by default.
* Run programs you do not trust in a VM.

## Tests
```bash
build/build-tests.sh      # once: compiles tests/bin/{argv,argv32,d3dprobe}.exe
tests/run-tests.sh        # full suite (incl. copying the project for the relocation test)
tests/run-tests.sh --quick
```
Covered: prefix init and persistence, exit status, arguments (spaces, empty,
quotes, Unicode), relative/absolute paths, working directory (incl. Unicode
and `/tmp`), launch through a symlink, missing file, host Wine isolation,
library resolution, bundled userspace, DXVK/VKD3D-Proton in the prefix,
installed VC++ runtimes, Vulkan on GPU and CPU, NVIDIA passthrough, real
Direct3D 9/11/12 device creation on GPU and D3D9/11 on CPU, DXVK active, 32-bit
program via WoW64, GPU access of programs started detached by a launcher, audio socket, parallel launches, unique logs, debug
logging, `~/.wine` untouched, missing `bwrap` diagnosis, relocation of a full
copy, no absolute project path stored.
Last result (Kubuntu 26.04.1, kernel 7.0, RTX 4060 Laptop, driver
595.112.07, btrfs): **47 passed, 0 failed**.

## Troubleshooting
| Symptom | Check |
|---|---|
| `bubblewrap (bwrap) is not installed` | `sudo apt install bubblewrap` |
| `the sandbox could not be started` | user namespaces disabled or AppArmor restriction; use the distribution's `/usr/bin/bwrap` (it has the AppArmor profile) |
| warning about NVIDIA kernel module vs. libraries | the driver was updated without a reboot → reboot |
| program starts but is very slow, `--runner-info` lists only `llvmpipe` | no usable GPU driver on the host (CPU rendering) |
| program fails | read the log printed by the launcher; rerun with `--runner-debug` |
| game needs a fix | find its id in the umu database and use `--runner-gameid=umu-<id>`; try `--runner-workdir=exe` |
| everything hangs | `./wine --runner-kill` |
| broken prefix | `./wine --runner-kill; mv prefix prefix.broken; ./wine --runner-init; build/install-components.sh` |

## Known limitations
* Tested only on Kubuntu 26.04 with an NVIDIA GPU. AMD/Intel GPUs are expected
  to work through the bundled Mesa but have not been tested; portability to
  other distributions has not been tested.
* `bwrap` is a host dependency.
* The project directory must be on a POSIX filesystem (not NTFS/exFAT/FAT).
* Kernel-level anti-cheat does not work; the Proton EasyAntiCheat/BattlEye
  runtimes from Steam are not included. Games that need the Steam client (DRM,
  Steam API) do not run without it.
* Only the new WoW64 mode is available; a few old 32-bit programs work better
  with classic WoW64, which would require i386 Linux libraries.
* Native Wayland (`PROTON_ENABLE_WAYLAND=1`), HDR and hybrid-graphics GPU
  selection are passed through but untested.
* .NET Framework 4.8 installs and registers correctly; individual .NET
  programs have not been tested.
* GUI programs were not checked visually by the automated tests (device
  creation, not rendering, is tested).

## Licensing
| Component | License |
|---|---|
| This project's scripts (launcher, build scripts, tests) | MIT, see `LICENSE`. Covers only these files, not the bundled third-party components below. |
| GE-Proton (Proton: BSD-3-Clause; Wine: LGPL-2.1+; DXVK: zlib; VKD3D-Proton: LGPL-2.1; dxvk-nvapi: MIT; Wine Mono: MIT and others; Wine Gecko: MPL-2.0; fonts: OFL) | see `runtime/wine/LICENSE`, `runtime/wine/LICENSE.OFL`, `runtime/wine/PATENTS.AV1` |
| Debian packages in the rootfs | free software licenses, per package in `runtime/rootfs/usr/share/doc/*/copyright`; list in `runtime/rootfs/etc/runner-packages.tsv` |
| NVIDIA driver | **not bundled**; used from the host |
| Microsoft Visual C++ redistributables, core fonts, .NET | Microsoft license terms; **not part of the source repository**, downloaded from official sources on the building machine. Installing them means accepting Microsoft's terms. **Release archives contain them inside `prefix/`: use them on your own machines and do not publish them.** |
