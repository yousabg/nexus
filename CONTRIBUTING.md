# Contributing

```sh
swift build
swift test
python3 -B Tests/test_codex_session.py
```

The tests don't start any agents or use any model.

To try a build without touching your own Nexus data, point it at another folder:

```sh
./build_app.sh
NEXUS_DATA_DIR=/tmp/nexus-dev ./Nexus.app/Contents/MacOS/Nexus
```

Things to keep in mind:

- The optional tools are pinned in `Resources/tools`. After changing a version, update its fingerprint or lock file and raise `REVISION` in `install.sh` and `AgentTools.swift`.
- New agent tools go in `CommsRouter`. If a tool can run commands or act without the user watching, add it to `PermissionMode.sensitiveTools`.
- Agents have full access by default. Anything else that opens access to the Mac or to an account should be off by default.
