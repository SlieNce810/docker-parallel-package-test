# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project overview

CI test framework for OpenCloudOS / TencentOS package releases. For each package in a release it validates: install/remove, binary command executability, systemd service start/stop, KABI (kernel ABI) compatibility, and kernel module loading. The system under test is the distro itself.

## Two execution paths (the core architecture)

1. **QEMU serial path** (original): `testcase/command-execute-whitelist.sh` → `tst_lib/ts_common.sh::test_package_command()`. Runs on the host (typically inside a QEMU VM), one package at a time. Produces a single TSV `package-command-result-<timestamp>.txt` (columns: `source-package`, `binary_package`, `install`, `command`, `remove`).

2. **Docker parallel path**: `testcase/command-execute-docker.sh` → `tst_lib/ts_docker.sh` spins up one container per package with a FIFO-token semaphore (`-j N`) and optional host-side read-only yum repodata cache pre-warming (`ts_docker_prepare_cache`). Each container runs `tst_lib/runner_in_container.sh` (install→command→service→remove) with `/pkgtest` bind mounts (avoiding systemd PID 1 `/tmp` tmpfs shadowing) and `TST_COMMAND_SKIP_CORE_PATTERN_WRITE=1`. Each container writes `<pkg>/result.txt` (`SRC_PKG`/`BIN_PKG`/`INSTALL`/`COMMAND`/`SERVICE`/`REMOVE`). `ts_aggregate_results()` merges these into a 6-column TSV `package-command-result-<stamp>.txt` plus `failure-summary-<stamp>.txt` (mapping each package to its first FAIL/UNKNOWN step and expanding per-command failure reasons).

3. **Shared command check library**: Both `ts_common.sh::test_command_execute()` and `runner_in_container.sh` source `tst_lib/ts_cmd_check.sh` and call `ts_cmd_check_one()` to share the 10-level binary executability strategy without drift.

## Three-layer code structure

- **`tst_common/`** — vendored reusable test-framework engine (`tst_main`, asserts, `tsuite`). Not a git submodule. Every shell case sources `tst_common/lib/common.sh`.
- **`tst_lib/`** — project business logic (`ts_common.sh`, `ts_docker.sh`, `ts_cmd_check.sh`, `runner_in_container.sh`, `Dockerfile.template`, `ts_common.py`).
- **`testcase/`** — individual cases (`command-execute-docker.sh`, `command-execute-whitelist.sh`, etc.) and package/repo data lists.
- **`tests/`** — verification suite for the Docker parallel framework (`tests/run_all.sh`, `tests/test_regression.sh`, plus Docker E2E/service/perf scripts).

## Common commands

```bash
make                                  # build C libs and test binaries
./tsuite list                         # list all test cases under testcase/
bash tests/run_all.sh                 # fast offline regression checks (no image pull)
bash tests/run_all.sh --docker        # full offline + real Docker E2E & systemd tests

./tsuite run testcase/command-execute-docker.sh <pkg-list> [desktop-white] [service-white] \
    [-j N] [--timeout S] [--cpu-limit N] [--memory-limit Xm] [--service-test] \
    [--keep-logs] [--no-cache] [--refresh-cache] [--output-dir DIR]
```
