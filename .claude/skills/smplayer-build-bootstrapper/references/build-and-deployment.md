# Native compilation and application deployment

## Build sequence and outputs

- Keep the revision header and qmake artifacts outside the source tree. Use the selected qmake with `win32-g++`, release configuration, the temporary include path and optional `PORTABLE_APP`; preserve the target architecture. Run selected `mingw32-make` with validated jobs. Validate the actual generated executable, not only exit code.
- Compile `simple_web_server.exe` with selected GCC, deterministic source enumeration and required Winsock linkage. Missing required source or output is fatal. Avoid changes to upstream sources or automatic edits of `.pro` to mask incompatible requirements.
- Use ASCII-compatible work paths for legacy Qt tools. Separate deployment staging from source/build and final output. Use the selected qmake paths and selected kit; do not copy arbitrary files from PATH or mutate global Qt configuration.

## Edition isolation and publication

- Resolve the source and verify the Qt and MinGW kits once. Generate the revision header, compile the web server and translations and resolve optional OpenSSL once per run.
- Build Portable with `DEFINES+=PORTABLE_APP` and Standard without it. Never reuse Makefiles, object files or deployment directories across editions. Preserve the working directory on failure.
- Put each edition under `<timestamp>/Portable/` or `<timestamp>/Standard/`, including single-edition builds. For Both, stage `Portable/` then `Standard/` under one private output directory. Validate each executable, runtime and manifest, then rename the common directory once. Do not publish a partial pair. Clean only the current run's stage on failure.

## Qt deployment invariants

- Verify qmake `QT_VERSION`, `QT_INSTALL_PREFIX`, `QT_INSTALL_PLUGINS` and `QT_INSTALL_BINS`; prefix must match selected kit. Unexpected deployment paths trigger the documented explicit deployment path rather than silently using unrelated plugins.
- Run selected `windeployqt --release --no-translations --compiler-runtime --dir ...` when paths permit. Capture combined diagnostic streams and exit code. Only exit 1 with the exact platform-plugin discovery diagnostic `Unable to find the platform plugin.` permits the historical fallback; unrelated failures must stay fatal. Do not skip deployment or turn any failure into success.
- Explicit deployment stages matching Qt and MinGW DLLs and plugin groups from the selected kits. `platforms/qwindows.dll` and required runtime DLLs must exist. `Complete-ManualDeployment` traverses PE imports iteratively with exact selected `objdump.exe`, checks x64 PE format and import names, resolves dependencies against deployment root, selected bins and Windows system directory; recognizes API-set contracts. Unresolved imports fail. Do not copy Windows system DLLs or broaden to arbitrary PATH.
- Current explicit deployment uses static import checking for the fallback path; it is not proof of all dynamic imports, plugin loading, runtime compatibility or operation on another Windows release. Any expanded validation must respect Windows API-set and loader semantics. Keep the app-local `qt.conf` with relative runtime plugin, translation and QML paths; do not confuse it with toolchain `bin/qt.conf` used for kit relocation.
- Follow upstream `setup/scripts/install_smplayer2.cmd` and `src/translator.cpp` for translations. Keep compiled SMPlayer catalogs, kit `qt_<locale>.qm` and `qtbase_<locale>.qm`, then apply only `qt_<locale>.qm` source overrides. Never bulk-copy `qt*.qm`. Test both editions with regional locales, Qt Help and Qt Declarative decoys.
- Fetch pinned official smplayer-themes and smplayer-skins revisions into separate caches. Reject modified caches without resetting them. Respect -NoThemes and -NoInstall. Use the selected Qt rcc -binary once per .qrc outside the checkouts. Package themes/<name>/<name>.rcc with icon styles and README files or skin main.css, plus separate license notices. Record both revisions. Test individual and combined deployments and opt-out.
- Compile translations with selected `lrelease` into a temporary directory, copy applicable Qt language translations, shortcut presets and upstream notices. Distinguish required output from optional files; never quietly omit required outputs. Preserve the user's optional OpenSSL and mpv behavior. Do not advertise secure HTTPS with EOL OpenSSL or a complete player distribution without an engine.
- Validate required files before publishing, write `build-info.txt` with source/commit/revision, edition, toolchain and executable SHA-256 as supported by current code, and publish a fresh timestamped directory. Do not claim a source-independent installer or bit-for-bit reproducible output.

For deployment regressions, inspect the exact selected Qt version's implementation: https://github.com/qt/qttools/blob/v5.15.2/src/windeployqt/main.cpp. Do not assume Qt 6 deployment options or discovery logic are supported by Qt 5.

Use the literal qmake expression `INCLUDEPATH+=$$quote($$OUT_PWD)` for the revision header. If the kit path contains spaces, resolve rcc.exe, uic.exe and moc.exe through the selected Qt bin directory at the front of the process PATH. In each fresh build tree, use make -o only for these three executable prerequisites. Validate all three tools even with -NoThemes. Keep the original paths and the upstream project unchanged.
