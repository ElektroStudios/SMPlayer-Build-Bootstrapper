# Repository baseline and contracts

## Project boundaries

- Repository: https://github.com/ElektroStudios/SMPlayer-Build-Bootstrapper
- Upstream source: https://github.com/smplayer-dev/smplayer (`master`).
- Historical upstream contribution: https://github.com/smplayer-dev/smplayer/pull/1452 (`compile_windows3.ps1`).
- Related design precedent: https://github.com/ElektroStudios/OpenHashTab-Build-Bootstrapper. Borrow principles, not unrelated MSVC/WiX or other projects' requirements.
- Main entry point: `src/smplayer_build_bootstrapper.ps1`; accompanying `README.md`, `LICENSE`, `.gitignore`, screenshots and agent instructions. This is not a VB.NET, WinForms or .NET solution and no automated test project is present in the supplied baseline.
- Maintain the script as a standalone distributable file, not dependent on the agent folders or other repository files at runtime. Agent files are development guidance only.
- The inspected attachment declares version 1.2 and MIT licensing for the bootstrapper. Do not transfer that license to upstream source or dependencies. Check actual versions and license notices before editing release metadata.

## Supported behavior

- Windows x64, Windows PowerShell 5.1, interactive console by default. Windows 10/11. Windows Server Core and stripped-down systems are outside the documented scope.
- Standalone mode: script beside a `smplayer` subdirectory; clone or reuse official master. Existing-checkout mode: script in the upstream root or explicit `-RepoDir`, build as-is (including source archives). Working directory is not the default source selector.
- `-DistDir` and `-BaseDir` select output and toolchain cache; defaults `smplayer-build` and `smplayer-toolchain` are siblings of source. Roots must be distinct and non-nested. Source and toolchain paths have restrictions from legacy tools (printable ASCII, ordinary spaces allowed, use Qt generator names from the verified process PATH for parentheses, prohibited metacharacters rejected on effective build paths).
- Select `-Target Portable|Standard|Both` or an explicit legacy Boolean (`-Portable:$true` for Portable, `-Portable:$false` for Standard). Reject both selectors together. Check binding presence with `$PSBoundParameters.ContainsKey`. Never infer a target from the Boolean default. Without a selector show 1 Portable, 2 Standard, 3 Both and 0 Exit. Empty, whitespace and invalid answers repeat the prompt. Exit cancels with code zero before provisioning and skips the final pause. Require an explicit selector with `-AssumeYes`. Redirected input also requires `-AssumeYes`. Standard produces an executable without `PORTABLE_APP`, not an installer. `-Jobs` controls make parallelism (valid range in current script 1..1024). Do not turn `-NoPause` into confirmation bypass; `-AssumeYes` is separate.
- `-NoInstall` disables missing prerequisite installation, not authorized source clone/update. `-UpdateSource` applies only to standalone mode and is explicit, never implicit.
- `-IncludeLegacyOpenSsl` and `-OpenSslDir` handle optional OpenSSL 1.1; `-MpvDir` copies an existing trusted mpv distribution. Do not automatically download playback engines, themes, skins, yt-dlp or installers unless requested. Keep obsolete TLS libraries opt-in, not a recommendation for secure HTTPS.

## Current implementation (verify on every relevant change)

Read the Qt 5 version, architecture and MinGW package from .github/workflows/build-windows-64.yml. A source archive must include this workflow. Missing, ambiguous or incompatible settings stop provisioning. Keep the pre-existing Qt-<version> cache name for win64_mingw81. Qualify other Qt cache names by architecture. Python, uv and aqtinstall are provisioning choices. Verify the qmake prefix, Qt version, GCC version and target before building.

Flow: validate host -> select target -> validate paths and options -> display settings -> confirm -> lock cache -> acquire/validate source -> capture Git revision/status -> provision missing kits -> verify required files and selected versions -> isolate PATH and Qt environment -> shared GCC web server and translations -> separate out-of-source qmake/make build for each edition -> deploy runtime, plugins, translations, shortcuts, notices and optional components per edition -> validate output and write build information -> publish unique timestamped directory -> restore process environment and release resources.

Outputs: `smplayer.exe`, `simple_web_server.exe`, matching Qt/MinGW libraries, `qt.conf`, `platforms/qwindows.dll`, translations, applicable shortcuts/notices, `build-info.txt` and optional files. The recorded SHA-256 is for the generated SMPlayer executable, not a claim that all dependency archives received independent SHA-256 verification. Output is the frontend and runtime files, not a complete official distribution or NSIS installer. Actual media playback requires a compatible external engine.

Read the current script and README before changing these contracts. Keep examples, version statements and requirements aligned with verified behavior; do not duplicate changing constants across agent instructions as normative requirements.

## Output, dependencies and verification

Read the Qt 5 version, architecture and MinGW package from .github/workflows/build-windows-64.yml. A source archive must include this workflow. Missing, ambiguous or incompatible settings stop provisioning.

Reuse compatible cached kits and separate Qt builds for different MinGW architectures. Keep the independent Portable and Standard packaging layouts.

Use regional grouping for displayed counts and sizes. Keep versions, checksums, identifiers and machine inputs literal. Run the offline scripts in `tests/` individually with `-NoProfile` (`Test-Downloads.ps1`, `Test-Menu.ps1`, `Test-Requirements.ps1`, `Test-Targets.ps1`).

## Git working tree

Keep bootstrapper reports, backups and private packaging stages outside the upstream checkout. Never edit upstream Git ignore rules, index or tracked files to hide generated artifacts. Compare Git status before and after a repeated build, including untracked files. Preserve pre-existing changes and recovery files. Keep qmake intermediates and edition manifests outside the upstream checkout. Run `tests/Test-GitStatus.ps1` with Git available.

## Repository layout

Keep `src/smplayer_build_bootstrapper.ps1` self-contained and keep `tests/` at the repository root. Update README links, test paths and `.sonarcloud.properties` together. Run `tests/Test-Layout.ps1` after layout changes. Anchor standalone paths to the script directory even inside `src/`. Never use the presence of tests or a README to select the parent directory. Preserve explicit overrides and upstream checkout behavior. Preserve the release asset filename.
