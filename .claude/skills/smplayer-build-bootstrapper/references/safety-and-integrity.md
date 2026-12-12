# Filesystem, process and dependency integrity

## Ownership and publication

- Treat source directories, existing caches, existing builds, external tool installations and supplied mpv/OpenSSL folders as user-owned. Do not overwrite, reset, delete or repair them automatically. Reject incomplete/incompatible cache entries with actionable errors; use a new validated cache identity for an intentionally different kit.
- Resolve and validate full filesystem paths before side effects; reject drive/share roots, unsafe legacy-tool paths and overlapping source/cache/output roots. Compare path containment with directory boundaries, not simple string prefixes. Consider junctions, symbolic links, reparse points, alternate paths and race conditions when changing destructive operations; lexical containment alone is not proof of physical isolation.
- Preserve cache locking and unique operation-owned clone, build, archive and publication staging directories. Never remove a predictable shared temporary directory or a user-supplied root. Track ownership immediately after creation and transfer; after publication clear staging ownership. Do not delete another process's lock or stage.
- Stage a new source checkout privately, validate it before publication, and never replace an existing destination. Validate new toolchain contents before reuse/publication; ensure a partial download or failed validation cannot masquerade as a valid cache. For any change to this flow explicitly test interrupted provisioning and cache collisions.
- Publish only a validated new timestamped output directory on the same destination volume, using a no-overwrite move. Preserve earlier output and source files even after failure. Cleanup is restricted to the current run's staging resources and must not hide the primary failure.

## Network and package trust

- Use official upstream and vendor endpoints over HTTPS, verified package identifiers and documented release/metadata APIs. Treat remote metadata, archive names and checksums as untrusted data, never commands. Do not execute remote scripts, embed secrets, change execution policy globally, disable TLS/certificate checks or bypass OS policies.
- Verify the official MinGit and uv ZIP digests before extraction.
- For any newly introduced direct archive download, bind the expected checksum to the exact asset, version and architecture. Obtain a published SHA-256 from the official release asset digest, signed manifest or official checksum companion; validate format and match before extraction. A locally computed checksum alone does not establish authenticity. If no trustworthy expected digest is available, fail or require an explicitly approved alternate trusted provisioning contract. Do not claim independent SHA-256 verification for existing aqtinstall operations without verifying its real mechanism.
- If adding extraction code, reject absolute/traversal/device/ADS paths, unsafe links, duplicate or colliding entries and paths escaping the stage. Account for case-insensitive Windows names and resource limits. Use an owned staging directory, validate extracted layout, version, architecture and runtime before publishing. Do not execute extracted binaries before archive integrity is checked.
- `-NoInstall` must stop missing dependency provisioning before any install/download for that purpose, including any optional future tool such as UPX. Source cloning/updating is a separate documented operation. Respect user confirmation, supported permissions and local environment; do not silently escalate.
- For deployment, copy only validated files from the selected kits or explicitly supplied trusted external runtime directories. Never resolve a DLL from an arbitrary PATH directory, download from a DLL website or copy Windows system DLLs into the application distribution.

## Download progress

Keep progress suppression local to metadata lookup. Preserve transfer and ZIP progress.

If a future change introduces direct file downloads, follow the sibling bootstrappers. Prefer native `curl.exe` with visible progress and HTTPS-only redirects, use foreground BITS when curl is absent or reports a recoverable transfer error and use locally progress-disabled `Invoke-WebRequest` as a final fallback. Preserve cancellation and authoritative integrity checks.
