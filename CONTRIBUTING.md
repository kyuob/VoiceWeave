# Local checks

The code is provided under the [MIT License](LICENSE). Keep the license file with redistributed copies. Keep the current build offline. Run `bash scripts/test.sh` and `bash scripts/build.sh` on Apple Silicon with Xcode 26 or newer. The signed local bundle is placed in `output`. Use an unused destination for a new build. Keep the bundled LyricSplice tests passing.

Use synthesized signals in tests. Never attach a project, recording, key, personal transcript, build log with user paths or recovery folder. Reproduce a defect with a synthetic case and include the OS, architecture, steps and observed result. Security-sensitive reports require a private channel before any disclosure.
