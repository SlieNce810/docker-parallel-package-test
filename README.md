# Docker 并发软件包测试框架（yum-ci-pkg-test）

面向 **OpenCloudOS / TencentOS** 发行版的软件包 CI 功能测试框架。在保留原有 QEMU 串行入口（`command-execute-whitelist.sh`）完全不变的基础上，新增基于 **Docker 独立容器并发 + systemd PID 1 容器化** 的软件包自动化测试路径（`command-execute-docker.sh`），完成单包 **安装 → 命令可执行性验证 → systemd 服务启停 → 卸载** 全流程验证与严格对账报告。

---

## 核心特性

- **双路径兼容与判定收敛**
  - 原 QEMU 串行用例 `testcase/command-execute-whitelist.sh` 保持不动，继续按需在 VM 中运行。
  - 抽取共享命令判定库 [ts_cmd_check.sh](tst_lib/ts_cmd_check.sh)（10 级策略：`--help` → `--version` → core dump → 缺库 → `realpath` 断链 → `strace` ELF exec 跟踪 → 裸执行 → 帮助关键词 → 脚本文件忽略 → 失败），QEMU（`test_command_execute`）与 Docker（`runner_in_container.sh`）两路径共用同一实现，消除策略漂移。
  - 容器内默认设置 `TST_COMMAND_SKIP_CORE_PATTERN_WRITE=1`，避免容器写入内核全局 `/proc/sys/kernel/core_pattern` 污染宿主机或并发互相覆盖。
- **独立容器并发与失败隔离（FIFO 令牌信号量）**
  - 纯 Bash 命名管道（`mkfifo`）信号量控制 `-j N` 并发度，无额外外部依赖。
  - 每包启动独立容器，子 shell 异常兜底释放令牌（`|| true`），单包崩溃/超时不影响其余并发任务；容器挂载 `--cpus` / `--memory` / `timeout` 配额并附带 `yum-ci.run=<run_id>` 标签，支持 Ctrl+C / 异常退出精确清理本轮残留容器。
- **宿主机 repodata 缓存预热**
  - 为避免每个容器重复下载全量 yum 元数据（OpenCloudOS 9 下 BaseOS/AppStream/extras/EPOL 约 40 MB/容器），`ts_docker_prepare_cache` 在每轮测试前预热宿主机缓存（默认 TTL 6h），各容器只读挂载后 `cp -a` 到各自私有 `/var/cache/dnf`，兼顾并发零锁竞争与带宽节省（支持 `--no-cache` / `--refresh-cache`）。
- **systemd 容器化服务测试（`--service-test`）**
  - 启用 `--service-test` 时，采用 **detached `--privileged --cgroupns=host --entrypoint /sbin/init` + `docker exec`** 让 systemd 作为容器 PID 1 引导；宿主机轮询 `systemctl is-system-running` 进入 `running`/`degraded` 后再 `docker exec` 执行测试，真实校验 `.service`/`.socket`/`.target` 单元的 `start → is-active → stop`。
  - 容器内工作目录统一挂载至 `/pkgtest`（而非 `/tmp`），避开 systemd PID 1 在 `/tmp` 挂载 tmpfs 遮蔽 bind mount 的问题。
  - 自动跳过模板单元（`*@.*`），自动降级无 systemd 环境为 `SERVICE:SKIP:容器无systemd运行`，支持 `service-white.pkg` 特殊服务跳过。
- **严格对账与排障报告**
  - 输出兼容 `package-command-result-<时间>.txt` 的 6 列 TSV（`source-package`, `binary_package`, `install`, `command`, `service`, `remove`）及分类汇总 `failure-summary-<时间>.txt`。
  - 按执行顺序（`install > command > service > remove`）将每个包归入**首个失败或缺失（`UNKNOWN`）步骤**，彻底修正容器超时/崩溃无结果被误判为通过的问题；命令失败按单条命令展开原因（core dump / 缺库 / 符号链接失效 / ELF exec 失败），确保 `通过 + 失败 + 跳过 = 待测总数` 且各类失败计数之和等于失败总数。
  - 失败包容器日志默认保留至 `docker-logs-<时间>/`（可通过 `--keep-logs` 保留全部容器日志）。

---

## 目录结构

```text
.
├── testcase/
│   ├── command-execute-docker.sh      # Docker 并发测试主入口（新增）
│   ├── command-execute-whitelist.sh   # QEMU 串行测试主入口（保留不变）
│   ├── pkg-to-test.list / ocs-pkgs.list
│   ├── desktop-white.pkg              # 桌面白名单（跳过命令测试）
│   └── service-white.pkg              # 特殊服务白名单（跳过服务启停）
├── tst_lib/
│   ├── ts_docker.sh                   # 镜像构建、repodata 缓存、容器调度、信号量、结果聚合
│   ├── runner_in_container.sh         # 容器内测试执行器（install -> cmd -> service -> remove）
│   ├── ts_cmd_check.sh                # 双路径共享命令可执行性判定库
│   ├── Dockerfile.template            # 测试镜像模板（strace/file/coreutils/gawk/systemd）
│   └── ts_common.sh                   # 公共业务库（已复用 ts_cmd_check.sh）
├── tests/
│   ├── run_all.sh                     # 统一测试入口（离线回归 / --docker 全量 E2E）
│   ├── test_regression.sh             # 离线快速回归测试（语法/CRLF/判定/聚合/CLI/过滤）
│   ├── _build_image.sh                # 构建 ocs-pkg-test:latest 镜像
│   ├── _test_aggregate.sh             # 结果聚合与对账验证
│   ├── _test_service.sh               # 服务测试三分支验证
│   ├── _test_systemd.sh               # 容器 PID 1 systemd 引导探针
│   ├── _test_robust.sh                # 超时与并发隔离验证
│   ├── _test_e2e_perf.sh              # 串行 vs 并发性能对比脚本
│   ├── test_single.sh                 # 单包 E2E 验证
│   ├── test_full.sh                   # 普通包/桌面/服务白名单多包验证
│   └── docker_e2e_test.sh             # ts_docker 库 E2E 验证
└── docs/
    ├── command-execute-docker-实施方案.md
    ├── command-execute-docker-性能对比报告.md
    ├── command-execute-docker-缺陷修复与回归报告.md
    └── command-execute-docker-PR4借鉴与验收报告.md
```

---

## 快速开始

### 1. 环境准备

- Linux 宿主机或 WSL2（已安装并启动 Docker daemon）
- 宿主机可用 `bash`、`docker`、`awk`、`grep`、`sed`、`realpath`

### 2. 运行主用例

```bash
# 通过 tsuite 运行（默认并发 -j 4）
./tsuite run testcase/command-execute-docker.sh \
    testcase/pkg-to-test.list \
    testcase/desktop-white.pkg \
    testcase/service-white.pkg

# 或直接运行脚本并启用 systemd 服务测试
./testcase/command-execute-docker.sh \
    -j 4 --timeout 300 --service-test --output-dir ./results \
    testcase/pkg-to-test.list \
    testcase/desktop-white.pkg \
    testcase/service-white.pkg
```

### 3. CLI 参数说明

| 参数 | 说明 | 默认值 |
|---|---|---|
| `pkg_list` | 待测软件包列表文件（必填，自动过滤 `debuginfo`/`debugsource`/`i[3-6]86`/`livepatch-kernel-` 并去重） | - |
| `desktop_white` | 桌面白名单文件（跳过命令测试） | `testcase/desktop-white.pkg` |
| `service_white` | 服务白名单文件（跳过服务启停） | `testcase/service-white.pkg` |
| `-j, --jobs N` | 并发容器数 | `4` |
| `--timeout SEC` | 单容器超时秒数 | `600` |
| `--cpu-limit N` | 单容器 CPU 核数限制 | `1` |
| `--memory-limit M` | 单容器内存限制 | `512m` |
| `--service-test` | 启用容器内 PID 1 systemd 服务测试 | 关闭 |
| `--keep-logs` | 保留全部包容器日志（默认仅保留失败包日志） | 关闭 |
| `--output-dir DIR` | TSV 与失败汇总输出目录 | 调用时当前目录 |
| `--cache-dir DIR` | 自定义宿主机 repodata 缓存目录 | `~/.cache/yum-ci-pkg-test/<image>_<mirror>` |
| `--refresh-cache` | 强制刷新宿主机 repodata 缓存 | 关闭 |
| `--no-cache` | 禁用宿主机 repodata 缓存 | 关闭 |
| `--mirror URL\|tencent` | 覆盖容器内 OpenCloudOS yum 镜像源（`tencent` 等效 `mirrors.tencent.com`） | 默认使用镜像内置源 |
| `--allow-pkg-fail` | 存在失败包时仍返回退出码 0（仅生成报告） | 关闭 |

环境变量覆盖：
- `DOCKER_BASE_IMAGE`：覆盖自动识别的基础镜像（如 `opencloudos/opencloudos9-minimal`）。
- `DOCKER_TEST_IMAGE`：覆盖构建产出的测试镜像标签（默认 `ocs-pkg-test:latest`）。
- `DOCKER_YUM_MIRROR`：覆盖 OpenCloudOS yum 镜像源 URL（等效 `--mirror`）。
- `DO_SERVICE_TEST=yes`：等效于 `--service-test`。

---

## 实测性能数据

### 1. 物理机锁频实测（ThinkPad T490：i7-8665U 4C8T 锁定 1.90 GHz / 关睿频，Ubuntu 26.04 + Docker 29.9.3，`--mirror tencent`）

**缓存 A/B 对比（6 包：`tree jq less nano bc cpio`，`-j 4`，`--cpus 1 --memory 512m`）**：

| 模式 | 墙钟耗时 | 加速比 / 降幅（vs `--no-cache`） | 详情文档 |
|---|---|---|---|
| `--no-cache`（每容器独立拉取 ~40 MB 元数据） | 94.51 s | 1.00x (基线) | [性能对比报告](docs/command-execute-docker-性能对比报告.md#七物理机锁频对比测试2026-11-28t490) |
| `--refresh-cache`（含首次 1 次缓存预热 + 6 包） | 38.84 s | **2.43x**（**-58.9%**） | [性能对比报告](docs/command-execute-docker-性能对比报告.md#七物理机锁频对比测试2026-11-28t490) |
| 复用预热 repodata 缓存 | **15.94 s** | **5.93x**（**-83.1%**） | [性能对比报告](docs/command-execute-docker-性能对比报告.md#七物理机锁频对比测试2026-11-28t490) |

**20 个未预装实用包并发扩展曲线（复用预热缓存，全流程 `install → ELF 命令校验 → remove`，20/20 PASS）**：

| 并发度 | 墙钟耗时 | 加速比（vs `-j 1`） | 耗时降幅 |
|---|---|---|---|
| `-j 1`（串行基线） | 119.28 s | 1.00x | 基线 |
| `-j 2` | 56.31 s | **2.12x** | **-52.8%** |
| `-j 4` | 38.95 s | **3.06x** | **-67.3%** |
| `-j 8` | **34.58 s** | **3.45x** | **-71.0%** |

### 2. WSL2 早期 6 包实测（无 repodata 缓存基线）

以下数据为优化引入宿主机 repodata 缓存前，在 WSL2 + `opencloudos9-minimal` 下测得：

| 测试批次 | 方案 | 墙钟耗时 | 加速比 / 变化 | 详情文档 |
|---|---|---|---|---|
| `tree bc less unzip gzip tar` | 串行基线（逐容器） | 117 s | 1.00x | [性能对比报告](docs/command-execute-docker-性能对比报告.md) |
| `tree bc less unzip gzip tar` | Docker 并发 `-j 3` | **81 s** | **1.44x**（-31%） | [性能对比报告](docs/command-execute-docker-性能对比报告.md) |
| `tree jq less nano bc cpio` | Docker 串行 `-j 1` | 126 s | 1.00x | [缺陷修复与回归报告](docs/command-execute-docker-缺陷修复与回归报告.md) |
| `tree jq less nano bc cpio` | Docker 并发 `-j 4` | **72 s** | **1.75x**（**-43%**） | [缺陷修复与回归报告](docs/command-execute-docker-缺陷修复与回归报告.md) |

> **口径说明**：报告中若涉及 320 包全量耗时推算，均明确标注为基于单包均时的理论估算（受仓库 IO 竞争限制），并非 QEMU VM 实测数据。

---

## 回归与端到端验证

```bash
# 1. 快速离线回归（无需拉取 OpenCloudOS 镜像，检查语法/CRLF/判定策略/聚合对账/CLI）
bash tests/run_all.sh

# 2. 全量容器端到端验证（含镜像构建、PID 1 systemd 服务启停、白名单跳过、失败日志保留）
bash tests/run_all.sh --docke
```
