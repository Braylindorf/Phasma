# Security

For a sensitive report, use **Security → Report a vulnerability** on the Phasma
repository when available. Keep details and sample files out of public issues.
Include the app version and build, macOS version, chip, impact and minimum steps
to reproduce. Use synthetic media and remove names and private paths from attachments.

Open projects and LUTs from trusted sources. Project packages can reference files
outside the package. Keep a backup of important work.

Verify the matching SHA-256 checksum and app signature as described in the
[installation guide](README.md#install-a-packaged-build). Discard a copy if either
check fails. The app is signed ad hoc and has no Apple notarization.
