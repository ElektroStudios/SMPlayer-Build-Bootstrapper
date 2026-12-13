![SMPlayer](./images/banner.png)

# SMPlayer Build Bootstrapper

## Overview

This repository provides [`src/smplayer_build_bootstrapper.ps1`](src/smplayer_build_bootstrapper.ps1), a standalone, interactive PowerShell script designed to automate the entire [SMPlayer](https://github.com/smplayer-dev/smplayer) build process for 64-bit Windows, from obtaining the source code, preparing the build environment and installing missing dependencies to compiling the application and deploying its required runtime files.

You can download and run the script on its own: it automatically clones the official SMPlayer `master` branch if no local source checkout is available beside it. Alternatively, place it in an existing SMPlayer repository root or specify `-RepoDir` to build that particular checkout.

It complements the official [`compile_windows2.cmd`](https://github.com/smplayer-dev/smplayer/blob/master/compile_windows2.cmd) and builds upon the PowerShell build script originally submitted in [PR #1452](https://github.com/smplayer-dev/smplayer/pull/1452).

## Dependency recovery

Public file transfers can switch from `curl.exe` to foreground BITS and then `Invoke-WebRequest` on recoverable network or HTTP errors. Cancellation and failed integrity checks do not authorize installation.

Reuse working Git or cached MinGit first. If the GitHub API is unavailable, read MinGit metadata from Scoop Main and verify the official GitHub archive. If portable acquisition is unavailable, install Git for Windows via WinGet.

For uv, try the GitHub ZIP and then the SHA-256 verified PyPI wheel before WinGet. For Python 3.12, try the private uv runtime and then the SHA-512 verified NuGet package before WinGet. Keep aqtinstall in its isolated environment.

When a package requires WinGet, the script checks the client, tries to register App Installer, then uses `Microsoft.WinGet.Client` to install or repair WinGet and verifies it again. This may install the NuGet provider and the module from PowerShell Gallery for the current user. `-NoInstall` blocks these changes. Windows policies or missing AppX components can prevent setup.

## Motivation

I wanted to build SMPlayer from the latest source code without waiting for another official release or manually setting up Qt, MinGW and the other tools required to compile it.

Rather than repeating the same environment setup and build commands every time, I developed a script to automate the process and keep the source checkout separate from the toolchain and generated builds.

My goal is a convenient and repeatable build experience that is not tailored exclusively to my development environment. This independent repository provides a place to maintain the script and make it available to other users regardless of the status of the original upstream contribution.

See also my other [Build Bootstrapper projects](https://github.com/ElektroStudios?tab=repositories&q=Bootstrapper) for a similar approach to Windows build automation.

## Screenshots

These screenshots show an earlier release. Version 1.2 adds a target menu before the configuration summary.

<p align="center">
  <img src="./images/screenshot_01.png" width="48%" alt="01" />
  <img src="./images/screenshot_02.png" width="48%" alt="02" />
</p>

<p align="center">
  <img src="./images/screenshot_03.png" width="48%" alt="03" />
  <img src="./images/screenshot_04.png" width="48%" alt="04" />
</p>

## Features

### Automatic source acquisition

- **Standalone mode:** Clones the official `https://github.com/smplayer-dev/smplayer.git` repository at the `master` branch into a `smplayer` subdirectory alongside the script. The full Git history and tags are retained, and submodules are initialized during cloning.
- **Existing checkout mode:** Builds the checkout containing the separately downloaded script or the checkout specified with `-RepoDir`, without automatically updating or changing its branch.
- **Explicit source updates:** Reuses the existing standalone clone by default. `-UpdateSource` fetches and fast-forwards a clean official clone without resetting, discarding changes or switching branches.

### Interactive build configuration

The script checks workspace paths before target selection. Type the option number and press **Enter**. Enter **0** to exit. Confirm with **Y** or **N** followed by **Enter**. Empty or invalid input repeats the prompt.

- Displays the resolved source, toolchain, output and edition settings before modifying anything.
- Requires an explicit Y/N confirmation unless `-AssumeYes` is specified.
- Builds Portable and Standard separately with `Both`, reusing the checkout, toolchain, web server and translations.
- Supports configurable parallel compilation through `-Jobs`.

### Automatic dependency detection and installation

| Dependency | Resolution |
| --- | --- |
| Git | Reuses working Git or caches verified [MinGit](https://github.com/git-for-windows/git/releases) in the toolchain directory when required. |
| Python | Reuses compatible x64 Python 3.9–3.13 or asks uv for a private CPython 3.12 runtime under `Python/` without registering it on Windows. |
| [uv](https://github.com/astral-sh/uv) | Reuses compatible uv or extracts the verified Windows x64 ZIP under `uv/`. Required only to prepare the aqtinstall environment. |
| aqtinstall | Installs version 3.3.0 from PyPI using `uv pip install` into an isolated environment created with `uv venv`, without modifying the system Python environment. |
| Qt | Uses the Qt 5 kit selected by the Windows x64 workflow. Checks qmake version and prefix. |
| MinGW | Uses the matching x64 Qt tools package and verifies the compiler version and target. |
| OpenSSL 1.1 | Optional legacy runtime dependency. Use `-IncludeLegacyOpenSsl` to attempt provisioning from Qt mirrors, or `-OpenSslDir` to use an existing matching DLL pair. Not installed by default. |

Cached Qt and MinGW files and versions are checked before compilation. Incomplete or incompatible existing caches cause an explicit error rather than being silently overwritten. No Visual Studio, MSVC, CMake, or separate PowerShell 7 installation is required by this build configuration.

### Automated compilation and application deployment

- Generates the revision header from the Git commit count, where available.
- Builds `smplayer.exe` with qmake and `mingw32-make` and compiles `simple_web_server.exe` with GCC.
- Deploys Qt dependencies and plugins using `windeployqt`, supplemented by explicit runtime and plugin checks. If qmake reports unexpected deployment paths or `windeployqt` cannot discover the Windows platform plugin, deploys the selected Qt and MinGW files directly and checks their x64 PE imports using MinGW `objdump`. Other `windeployqt` failures remain fatal. A local `qt.conf` makes the runtime plugin paths relative to the application directory.
- Compiles SMPlayer translations and copies only Qt language catalogs (`qt_<locale>.qm` and `qtbase_<locale>.qm`), default shortcuts and upstream license notices. SMPlayer's `qt-translations` directory takes precedence for `qt_<locale>.qm`.
- Builds 26 icon themes from [smplayer-themes](https://github.com/smplayer-dev/smplayer-themes) and 6 skins from [smplayer-skins](https://github.com/smplayer-dev/smplayer-skins) by default. Qt's `rcc` compiles the resources once per run. Both editions receive the compiled files, styles and notices under `themes/` and `licenses/`.
- Git fetches pinned artwork revisions into separate directories under `-BaseDir` on first use, including when building an existing checkout. Later runs reuse clean copies. The revisions appear in `build-info.txt` and remain fixed with `-UpdateSource`. Use `-NoThemes` to skip both packages. With `-NoInstall`, Git must already be available for these sources.
- Supports copying an existing mpv distribution into the output with `-MpvDir`.
- Publishes a new timestamped output directory only after the required files have been checked. Records the source commit, build settings and executable SHA-256 checksum in `build-info.txt`.

### Download progress

MinGit and uv downloads use curl.exe, foreground BITS or Invoke-WebRequest. ZIP extraction reports progress. Managed Python, Python packages and Qt kits use the native progress reporting of uv and aqtinstall.

### Reliability and minimal side effects

- Uses isolated, uniquely named temporary directories for build and dependency staging. Reuses the validated `aqt-<version>/` environment and `uv-cache/` under `-BaseDir`.
- Reuses the dedicated Qt and MinGW cache on subsequent runs.
- Does not forcibly replace existing toolchain directories, source checkouts or previous builds.
- Keeps its PATH and Qt environment changes in the running process and restores them on exit. Package installation itself can modify the user or system environment.
- Checks native process exit codes and reports errors explicitly.
- Supports `-NoInstall` to prevent installing missing prerequisites. Source cloning or updating is still allowed.

### Optional command-line parameters

| Parameter&emsp;&emsp;&emsp;&emsp;&emsp;&emsp; | Description |
| --- | --- |
| `-RepoDir <path>` | Build an existing SMPlayer checkout. |
| `-DistDir <path>` | Parent directory for timestamped output folders. Defaults to `smplayer-build` beside the source. |
| `-BaseDir <path>` | Toolchain cache. Defaults to `smplayer-toolchain` beside the source. |
| `-Target <name>` | Select `Portable`, `Standard` or `Both` without the menu. |
| `-Portable <bool>` | Legacy PowerShell selector. `-Portable:$true` selects Portable and `-Portable:$false` selects Standard. Mutually exclusive with `-Target`. |
| `-UpdateSource` | Fast-forward the existing official standalone clone. |
| `-NoThemes` | Skip external icon themes and skins and their source downloads. |
| `-NoInstall` | Disable missing prerequisite installation. |
| `-AssumeYes` | Skip confirmation. Requires an explicit `-Target` or legacy `-Portable` value. |
| `-NoPause` | Skip the final pause. |
| `-Jobs <number>` | Set the number of parallel make jobs. Defaults to the logical processor count. |
| `-IncludeLegacyOpenSsl` | Attempt to acquire optional legacy OpenSSL 1.1 DLLs from Qt mirrors; reports a warning if unavailable. |
| `-OpenSslDir <path>` | Copy a matching pair of existing x64 OpenSSL 1.1 DLLs. |
| `-MpvDir <path>` | Copy an existing trusted mpv distribution containing `mpv.exe` into the output. |

## Requirements

- 64-bit Windows 10 or Windows 11 on x64, with Windows PowerShell 5.1.
- A writable source, toolchain and output location. Ordinary spaces are supported in source, toolchain and output paths. Keep source and toolchain paths short and use printable ASCII. Avoid `# & % ( ) ! ;` in those paths.
- Internet access for the initial source checkout and missing tools.
- Sufficient free disk space for the source, compiler, Qt toolkit and build artifacts.

Git, Python, uv, Qt and MinGW do not need to be manually installed beforehand on a supported environment.

## Usage

### Windows output folders

Each new run under `-build` uses local time, for example `2026∕12∕13 00∶59∶43`. The division slash (U+2215) and ratio sign (U+2236) are part of a single folder name. If that name already exists, the next run uses `2026∕12∕13 00∶59∶43 (2)`. Earlier builds stay intact.

Each selected edition has its own `Portable/` or `Standard/` subfolder with its executable, runtime files and build report. Selecting Both publishes the pair together.

### Portable dependencies

The first MinGit download uses the latest stable x64 ZIP and verifies its SHA-256 using the official GitHub release or Scoop Main metadata. Later runs use the local executable without a release lookup. `-NoInstall` allows existing tools only. Portable acquisition does not require WinGet.

### Windows path length

New cache names for MinGit and uv archives use 16 hexadecimal digits of the digest. The bootstrapper checks the full digest and can reuse existing files with longer names.

Qt generator commands use the selected tool names on the build process PATH when the Qt directory contains spaces or parentheses.

Spaces are supported in source and toolchain paths. Keep the existing printable ASCII and shell character restrictions. Choose a short `-BaseDir` to leave room for nested Qt headers. Temporary folders use compact identifiers. Checked paths must stay below 260 characters for files and 248 for directories. External tools can create additional files.

### Windows x64 workflow and cached kits

The script reads the Qt 5 version, architecture and MinGW package from `.github/workflows/build-windows-64.yml`. A source archive must include this workflow. Missing, ambiguous or incompatible settings stop provisioning.

The script reuses compatible cached kits and separates Qt builds by MinGW architecture. It runs qmake directly and packages Portable and Standard editions independently.

### Option 1 — Run the standalone script (recommended)

**Full repository** — Clone or extract this repository to a writable directory such as `C:\Nueva carpeta\SMPlayer-Build-Bootstrapper`. Open a 64-bit Windows PowerShell console in the repository root and run

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\src\smplayer_build_bootstrapper.ps1"
```

**Single file** — Download [`smplayer_build_bootstrapper.ps1`](https://raw.githubusercontent.com/ElektroStudios/SMPlayer-Build-Bootstrapper/main/src/smplayer_build_bootstrapper.ps1) and run this command from the folder containing the file

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\smplayer_build_bootstrapper.ps1"
```

The examples below use the repository layout. For a separate download, omit `src\` from the script path. In standalone mode the script uses its own directory as the base for default paths, regardless of the current working directory. In a full clone or ZIP this is `src/`.

Choose a target and review the configuration. Type **Y** to start or **N** to cancel, then press **Enter**. The script only obtains sources and dependencies after confirmation.

```text
Select build target:

  [1] Portable
  [2] Standard
  [3] Both

  [0] Exit

Select an option [0-3]:
```

| Choice | Result |
| --- | --- |
| 1 · Portable | Builds `smplayer.exe` with `PORTABLE_APP`. |
| 2 · Standard | Builds the regular executable without `PORTABLE_APP`. This does not create an installer. |
| 3 · Both | Compiles Portable first and Standard second, each in its own build directory. |
| 0 · Exit | Exits immediately without provisioning, building or pausing. |

There is no default selection. Blank input, whitespace and invalid choices repeat the prompt. Enter alone also leaves the Y/N confirmation pending.

A single target creates only its selected edition folder. This example shows Portable. Selecting Standard creates `Standard/` in the same position.

```text
SMPlayer-Build-Bootstrapper/src/
├── smplayer_build_bootstrapper.ps1
├── smplayer/
│   ├── .git/
│   └── src/
├── smplayer-toolchain/
│   ├── Qt-5.15.2/
│   └── MinGW-8.1.0/
└── smplayer-build/
    └── 2026∕12∕13 00∶59∶43/
        └── Portable/
            ├── smplayer.exe
            ├── simple_web_server.exe
            ├── build-info.txt
            ├── platforms/
            ├── themes/
            ├── licenses/
            ├── translations/
            └── ...
```

### Build both editions

```powershell
.\src\smplayer_build_bootstrapper.ps1 -Target Both
```

Both editions share the same source revision, Qt and MinGW. Separate qmake directories keep compiler flags and object files isolated. Each folder contains a complete deployment with its own `build-info.txt` and SHA-256 for `smplayer.exe`.

```text
smplayer-build/
└── 2026∕12∕13 00∶59∶43/
    ├── Portable/
    │   ├── smplayer.exe
    │   ├── build-info.txt
    │   └── ...
    └── Standard/
        ├── smplayer.exe
        ├── build-info.txt
        └── ...
```

The script publishes the timestamped folder only after both editions pass validation. If either build fails, earlier published folders remain intact.

### Build a newer revision later

By default, the script reuses the existing standalone checkout. To obtain newer official commits, run:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\src\smplayer_build_bootstrapper.ps1" -UpdateSource
```

This update is fast-forward-only and requires a clean checkout on the official `master` branch. Divergent history and local changes are not discarded.

### Option 2 — Build an existing SMPlayer checkout

Place the script in the root of your existing SMPlayer checkout, or specify the source path explicitly from PowerShell:

```powershell
.\src\smplayer_build_bootstrapper.ps1 -RepoDir 'D:\Projects\smplayer'
```

The existing source is built as-is, without cloning, fetching, pulling or switching branches.

### Unattended build with an existing toolchain

```powershell
.\src\smplayer_build_bootstrapper.ps1 -Target Portable -AssumeYes -NoPause -NoInstall
```

> [!IMPORTANT]
> Starting with version 1.2, unattended commands must specify a target. Add `-Target Portable` to an older command that relied on the previous default. With redirected input, also supply `-AssumeYes`. The `-NoPause` switch affects only the final pause.

### Standard edition with a custom output location

```powershell
.\src\smplayer_build_bootstrapper.ps1 -Target Standard -DistDir 'D:\Builds\SMPlayer'
```

### Include an existing playback engine

```powershell
.\src\smplayer_build_bootstrapper.ps1 -MpvDir 'D:\Tools\mpv'
```

SMPlayer is a graphical frontend for mpv and MPlayer. The playback engine is not required for compiling SMPlayer, and it is not downloaded or compiled by default. To play media, configure an existing engine in SMPlayer or provide a trusted mpv distribution as shown above. The standard edition flag does not produce an installer.

## Testing & Known Limitations

- **Windows Server Core and stripped-down Windows installations:** Not supported.
- **Architecture:** Targets x64 only. No x86 or ARM64 toolchain is provisioned.
- **Workflow example** — Qt 5.15.2 and MinGW 8.1.0 illustrate the directory layout above. They are old versions, and compatibility with future upstream commits or mirror changes is not guaranteed. The script is not a bit-for-bit reproducible build system.
- **Legacy HTTPS:** OpenSSL 1.1.1 reached end-of-life in September 2023. It is not downloaded by default. Qt HTTPS-dependent functionality may be unavailable without compatible DLLs. The optional legacy download can fail if Qt mirrors no longer carry those files.
- **Application deployment:** The output contains the compiled SMPlayer frontend and runtime files, not the complete official NSIS installer or official portable distribution. External playback engines, themes, skins, yt-dlp and other optional components are outside the default build scope.
- **Validation:** Earlier Windows x64 runs covered dependency provisioning, native compilation and Qt runtime deployment. The bootstrapper checks required output files and records the executable SHA-256 checksum in `build-info.txt`. The manual deployment fallback additionally checks static PE imports against the deployed files, selected toolchains and local Windows system directory. Existing cached kits are not repaired automatically; move an incomplete cache aside and rerun the script.

Run the offline checks from the repository root with PowerShell. These tests use simulated native tools and do not install dependencies.

```powershell
.\tests\Test-Menu.ps1
.\tests\Test-Requirements.ps1
.\tests\Test-Targets.ps1
.\tests\Test-Downloads.ps1
```

Further testing and contributions are welcome.

## AI Agent Support

This repository includes project-specific instructions and skills for AI-assisted development, code review, maintenance, documentation and testing.

- [`AGENTS.md`](AGENTS.md): shared engineering instructions and mandatory project skill for Codex and compatible agents.
- [`CLAUDE.md`](CLAUDE.md): Claude Code entry point for the same shared instructions.
- [`.agents/skills/smplayer-build-bootstrapper/`](.agents/skills/smplayer-build-bootstrapper/): project skill and technical references for Codex and compatible agents.
- [`.claude/skills/smplayer-build-bootstrapper/`](.claude/skills/smplayer-build-bootstrapper/): synchronized equivalent skill for Claude Code.

The guidance covers Windows PowerShell compatibility, source acquisition, dependency provisioning, Qt/MinGW toolchain compatibility, cache and download integrity, build and deployment, regression verification, and release preparation. 

Future toolchain design requirements are distinguished from implemented features. Both skill copies must be kept synchronized.

These files are for contributors and AI agents only. They are not required to run the standalone build script and do not introduce additional runtime dependencies.

## Disclaimer

This is an independent community tool created to provide an optional, convenient way to build SMPlayer locally. It is not officially affiliated with, endorsed by, or maintained by the SMPlayer project. SMPlayer and its third-party dependencies remain the property of their respective authors and are subject to their own licenses.

The script is provided as-is. Review it before running it, particularly when allowing automatic software installation. Any redistribution of compiled SMPlayer binaries must comply with the applicable upstream and third-party license terms.

## License

This project is licensed under the **MIT License** (`MIT`). See the [LICENSE](LICENSE) file for details.

The SMPlayer banner (`images/banner.png`) is a cropped adaptation of an [image published by SerwerWeb.pl](https://serwerweb.pl/en/2021/09/27/smplayer-instalacja-u-ubuntu/) ([original image](https://serwerweb.pl/wp-content/uploads/2021/09/SMPlayer-media-player.jpg)) and incorporates the SMPlayer logo. The original artwork's authorship and reuse terms have not been established. Third-party artwork and branding are not covered by this repository's MIT license; any applicable copyright and trademark rights remain with their respective holders.
