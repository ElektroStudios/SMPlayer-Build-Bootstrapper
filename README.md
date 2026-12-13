![SMPlayer](./images/banner.png)

# SMPlayer Build Bootstrapper

## Overview

This repository provides [`src/smplayer_build_bootstrapper.ps1`](src/smplayer_build_bootstrapper.ps1), a standalone, interactive PowerShell script designed to automate the entire [SMPlayer](https://github.com/smplayer-dev/smplayer) build process for 64-bit Windows, from obtaining the source code, preparing the build environment and installing missing dependencies to compiling the application and deploying its required runtime files.

## Motivation

I wanted to build SMPlayer from the latest source code without waiting for another official release or manually setting up Qt, MinGW and the other tools required to compile it.

Rather than repeating the same environment setup and build commands every time, I developed a script to automate the process and keep the source checkout separate from the toolchain and generated builds.

My goal is a convenient and repeatable build experience that is not tailored exclusively to my development environment. This independent repository provides a place to maintain the script and make it available to other users regardless of the status of the original upstream contribution.

See also my other [Build Bootstrapper projects](https://github.com/ElektroStudios?tab=repositories&q=Bootstrapper&type=public&sort=name) for a similar approach to Windows build automation.

## Screenshots

_These screenshots may show an earlier version of the script._

<p align="center">
  <img src="./images/screenshot_01.png" width="48%" alt="01" />
  <img src="./images/screenshot_02.png" width="48%" alt="02" />
</p>

<p align="center">
  <img src="./images/screenshot_03.png" width="48%" alt="03" />
  <img src="./images/screenshot_04.png" width="48%" alt="04" />
</p>

## Build targets

| # | Target | Output |
|---|---|---|
| 1 | `Portable` | `Portable/` with portable mode enabled |
| 2 | `Standard` | `Standard/` with normal settings storage |
| 3 | `Both` | Separate `Portable/` and `Standard/` folders |

## Requirements

- **System:** Windows 10 or 11 (x64) with 64-bit Windows PowerShell 5.1.
- **Workspace:** A short, writable directory path for the source, tools and build output. Spaces are supported. Avoid `#`, `&`, `%`, `!` and `;` in the directory path.
- **Network:** Internet access for the first build and any uncached dependencies.

## Automatic setup

The script prepares Git, Python and uv as needed. It selects Qt and MinGW from the upstream Windows workflow and caches them for later builds. Compiling SMPlayer does not require a playback engine.

The script reuses compatible tools and cached downloads. It can install WinGet automatically if a package needs it.

## Usage

### Run the standalone script

Save [smplayer_build_bootstrapper.ps1](https://raw.githubusercontent.com/ElektroStudios/SMPlayer-Build-Bootstrapper/main/src/smplayer_build_bootstrapper.ps1) in a writable folder, review it and open PowerShell there. If you cloned this repository, open PowerShell in `src/`.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".\smplayer_build_bootstrapper.ps1"
```

Type a menu number and press **Enter**. Review the configuration, then enter **Y** to start or **N** to cancel. Choose **0** to exit the menu.

The default build uses the official `master` branch. To compile local changes, point `-RepoDir` at an existing checkout or place the script in its root. The script keeps the packaged editions separate from the source.

| Folder beside the standalone script | Contents |
| --- | --- |
| `smplayer/` | Reusable source checkout |
| `smplayer-toolchain/` | Build tools and cached downloads |
| `smplayer-build/` | A new dated folder for each successful build |

When building an existing checkout, the toolchain and build folders stay beside the source directory.

### Examples

Run these commands from the folder containing the script.

```powershell
# Compile both editions
.\smplayer_build_bootstrapper.ps1 -Target Both

# Include an existing mpv distribution in the portable edition
.\smplayer_build_bootstrapper.ps1 -Target Portable -MpvDir 'D:\Tools\mpv'

# Build the standard edition from local source into a custom directory
.\smplayer_build_bootstrapper.ps1 -RepoDir 'D:\Projects\smplayer' -Target Standard -DistDir 'D:\Builds\SMPlayer'
```

## Command-line options

| Parameter | Description |
| --- | --- |
| `-Target <name>` | Select `Portable`, `Standard`, `Both`. Omit for the menu. |
| `-RepoDir <path>` | Build an existing source checkout. |
| `-BaseDir <path>` | Choose a separate toolchain cache. |
| `-DistDir <path>` | Publish to dated folders under an external directory. |
| `-MpvDir <path>` | Copy a folder containing `mpv.exe` into the package. |
| `-NoThemes` | Omit the official icon themes and skins. |
| `-Jobs <number>` | Limit parallel compilation jobs. |
| `-IncludeLegacyOpenSsl` | Try to download optional legacy OpenSSL 1.1 libraries. |
| `-OpenSslDir <path>` | Supply a matching pair of x64 OpenSSL 1.1 DLLs. |
| `-Portable <bool>` | Legacy alternative to `-Target`. Use `-Portable:$true` or `-Portable:$false`. |
| `-UpdateSource` | Update the managed source by fast-forward only. Local changes block the update. |
| `-NoInstall` | Disable automatic installation of missing prerequisites, including WinGet. |
| `-AssumeYes` | Skip the main confirmation with an explicit `-Target`. |
| `-NoPause` | Skip the final Enter prompt. |

## Known Limitations

- **Windows Server Core:** Not supported. If portable tools are unavailable, the script falls back to WinGet. WinGet requires `IsWow64Process2` and MSIX/AppX and cannot run on Server Core.
- **Playback engines:** Neither mpv nor MPlayer is compiled or bundled by default. The script can copy an existing mpv distribution with `-MpvDir`.
- **Online video (yt-dlp):** The script does not compile or download `yt-dlp`. It copies `yt-dlp.exe` only if the supplied mpv folder already contains it.
- **Legacy HTTPS:** OpenSSL 1.1.1 reached end-of-life in September 2023. It is not downloaded by default. Qt HTTPS-dependent functionality may be unavailable without compatible DLLs. The optional legacy download can fail if Qt mirrors no longer carry those files.
- **NSIS Packaging:** The script does not generate an NSIS installer.

## AI Agent Support

Contributors can use [AGENTS.md](AGENTS.md) or [CLAUDE.md](CLAUDE.md) for project guidance and [tests/](tests/) for regression checks. These files are optional when running the standalone script.

## Disclaimer

**The script is provided as-is. Use it at your own risk.** Review the script, the source revision and any playback binaries you supply before running the build.

This independent community project is unaffiliated with the upstream developers. Redistribution of compiled binaries is subject to the applicable upstream and third-party licenses.

## License

This project is licensed under the **MIT License** (`MIT`). See the [LICENSE](LICENSE) file for details.

The SMPlayer banner (`images/banner.png`) is a cropped adaptation of an [image published by SerwerWeb.pl](https://serwerweb.pl/en/2021/09/27/smplayer-instalacja-u-ubuntu/) ([original image](https://serwerweb.pl/wp-content/uploads/2021/09/SMPlayer-media-player.jpg)) and incorporates the SMPlayer logo. The original artwork's authorship and reuse terms have not been established. Third-party artwork and branding are not covered by this repository's MIT license; any applicable copyright and trademark rights remain with their respective holders.
