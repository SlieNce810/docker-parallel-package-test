# command-execute-docker.sh 实施计划

## 一、目标

创建独立新脚本 `command-execute-docker.sh`，在 Docker 容器中并行执行软件包的功能测试（安装→命令验证→服务测试→卸载），解决当前 QEMU 串行方案耗时长、隔离差的问题。

**核心原则**：不破坏现有 `command-execute-whitelist.sh` 和 `ts_common.sh`，复用已有判定逻辑，仅新增并行编排与结果汇总层。

---

## 二、架构决策

### 2.1 Docker 镜像方案

在宿主机上根据当前系统版本构建一个带基础工具的本地镜像，所有测试容器共用此镜像。

```
宿主机                          Docker
┌─────────────┐    ┌──────────────────────────────────┐
│ OS: OCS 23  │    │  基础镜像: opencloudos:23         │
│             │    │  + strace (命令检测用)             │
│  repo 配置   │───→│  + 挂载宿主 repo 配置             │
│             │    │                                  │
└─────────────┘    └──────────────────────────────────┘
```

**版本映射**（基于 `get_ts_release_type()` 的返回值）：

| ts_release_type | Docker 基础镜像 |
|---|---|
| `oc-8.x-x86_64` | `opencloudos/opencloudos:8` |
| `oc-9.x-x86_64` | `opencloudos/opencloudos:9` |
| `ocs-23-x86_64` | `opencloudos/opencloudos:23` |
| `ocs-2301-x86_64` | `opencloudos/opencloudos:23.1` |

如果宿主机发行版不在上述列表，脚本报错退出，提示用户设置环境变量 `DOCKER_BASE_IMAGE` 手动指定。

### 2.2 服务测试方案

**问题**：容器内测试 systemd 服务需要 `--privileged` + cgroup 挂载，复杂度高且有安全隐患；且 systemd 必须作为 PID 1 才能引导（后台 `&` 方式实测无法启动，报 "Couldn't find an alternative telinit implementation to spawn"）。

**决策**：默认（不传 `--service-test`）容器以 `bash` 直接跑 runner，不启动 init，启动快、开销小；此时所有服务测试标记为 `SERVICE:SKIP:未启用服务测试`。

启用服务测试（`--service-test`）时，采用 **detached `--entrypoint /sbin/init` + `docker exec`** 方案：systemd 作为 PID 1 引导容器，宿主机等待 `systemctl is-system-running` 进入 `running`/`degraded` 后，再 `docker exec` 在容器内执行 runner，runner 的 `start -> is-active -> stop` 分支才真正生效。

```
# 1) detached 启动 systemd 作 PID 1
docker run -d --privileged --cgroupns=host \
  -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
  --cpus N --memory Xm \
  -v <log_dir>:/tmp/logs -v <runner>:/tmp/runner.sh:ro -v <whitelists>... \
  --entrypoint /sbin/init ocs-pkg-test:latest

# 2) 等待就绪后在容器内执行 runner（env 经 docker exec -e 传入）
docker exec -e PKG_NAME=... -e DO_SERVICE_TEST=yes <container> bash /tmp/runner.sh

# 3) 清理
docker rm -f <container>
```

**前置条件**：镜像须含 systemd，本项目 `Dockerfile.template` 已 `yum install -y systemd`，故基础镜像无需自带 init。

**局限**（须明确）：
- 需宿主机内核支持 cgroup 透传（`--privileged --cgroupns=host -v /sys/fs/cgroup:rw`）；
- WSL2 / Docker Desktop 等环境下 systemd 通常仅达 `degraded`（部分默认单元在容器内无法启动），但**仍可正常启停被测服务**，不影响 start/status/stop 结论；
- 若 systemd 完全不可用（如 cgroup 受限），runner 检测到 `/run/systemd/system` 不存在会自动降级为 `SERVICE:SKIP:容器无systemd运行`，不计为失败；
- 服务测试模式因需启动 init，单容器启动开销高于默认模式，故默认关闭、按需开启。

### 2.3 并发模型

```
主脚本
  │
  ├── 构建基础镜像（一次性）
  │
  ├── 启动并发控制器（-j N 个槽位）
  │     │
  │     ├── 槽位1: [容器: 安装pkg1 → 命令测试 → 服务测试 → 卸载 → 写结果文件]
  │     ├── 槽位2: [容器: 安装pkg2 → 命令测试 → 服务测试 → 卸载 → 写结果文件]
  │     ├── ...
  │     └── 槽位N: [容器: 安装pkgN → 命令测试 → 服务测试 → 卸载 → 写结果文件]
  │
  ├── 等待所有容器完成
  │
  └── 汇总报告
```

并发控制使用 "命名管道（fifo）信号量" 模式，不依赖 GNU parallel 等外部工具，纯 bash 实现。

---

## 三、文件清单

| 文件 | 说明 |
|---|---|
| `command-execute-docker.sh` | 主入口脚本（testcase 目录下），符合 tsuite 用例规范 |
| `tst_lib/ts_docker.sh` | Docker 相关工具函数（构建镜像、启动容器、并发控制） |
| `tst_lib/ts_runner.sh` | 容器内部执行的测试脚本（install→command→service→remove） |
| `tst_lib/Dockerfile.template` | Docker 基础镜像构建模板 |

---

## 四、模块设计

### 4.1 主入口：`command-execute-docker.sh`

```
#!/bin/bash
# @用例名称: command-execute-docker
# @用例描述: Docker并发方式测试软件包安装、命令执行、服务启停

source "${TST_TS_TOPDIR}/tst_lib/ts_docker.sh"

参数解析（do_test）：
  参数1: 待测软件包列表文件（必填）
  参数2: 桌面白名单文件（可选，默认 testcase/desktop-white.pkg）
  参数3: 需特殊配置的服务包列表文件（可选，默认 testcase/service-white.pkg）

可选参数（环境变量 / 命令行 -j N 形式）：
  -j N               并发容器数（默认: CPU核数）
  --timeout SEC      单容器超时秒数（默认: 600）
  --cpu-limit N      每容器 CPU 限制（默认: 1 核）
  --memory-limit M   每容器内存限制（默认: 512m）
  --service-test     启用容器内服务测试（默认: 跳过服务测试）
  --keep-logs        保留所有容器日志（默认: 仅保留失败容器日志）
  --output-dir DIR   结果输出目录（默认: 当前目录）

执行流程：
  1. 校验参数和环境（docker 可用、镜像可拉取）
  2. 构建基础 Docker 镜像（ts_docker_build_base_image）
  3. 读取包列表，按并发度分批
  4. 逐个容器启动（ts_docker_run_one），用信号量控制并发数
  5. 收集所有容器结果文件
  6. 汇总生成报告（ts_aggregate_results）
```

### 4.2 Docker 工具函数：`tst_lib/ts_docker.sh`

```bash
# 函数清单

# 构建基础测试镜像（仅在首次调用时构建）
# 1. 确认镜像 tag（从宿主机 /etc/os-release 推断）
# 2. docker pull 基础镜像
# 3. docker build -f Dockerfile.template 安装 strace
# 4. 缓存镜像 tag，避免重复构建
ts_docker_build_base_image()

# 从宿主机 /etc/os-release 获取 Docker 镜像名
# 返回: "opencloudos/opencloudos:23"
ts_docker_get_base_image()

# 为一个包启动测试容器，阻塞直到完成或超时
# $1: 软件包名（用于日志目录命名）
# $2: 临时目录路径
# 返回: 容器退出码
ts_docker_run_one()

# 并发信号量：获取一个执行槽位
ts_docker_acquire_slot()

# 并发信号量：释放一个执行槽位
ts_docker_release_slot()
```

**信号量实现**（核心并发控制）：

```bash
# 使用命名管道 fifo 实现信号量
ts_docker_init_semaphore() {
    local max_jobs=$1
    local fifo_path="$g_workdir/semaphore.fifo"
    mkfifo "$fifo_path"
    exec {g_semaphore_fd}<>"$fifo_path"  # 打开读写，管道不阻塞
    # 放入 N 个令牌
    for ((i=0; i<max_jobs; i++)); do echo >&${g_semaphore_fd}; done
}

ts_docker_acquire_slot() {
    read -u ${g_semaphore_fd}  # 读一个令牌，无令牌时阻塞等待
}

ts_docker_release_slot() {
    echo >&${g_semaphore_fd}  # 归还令牌
}
```

### 4.3 容器内测试脚本：`tst_lib/ts_runner.sh`

这是每个容器内部执行的实际测试逻辑，复用 `ts_common.sh` 中的函数。

```bash
#!/bin/bash
# 此脚本被注入到 Docker 容器中执行
# 接收环境变量:
#   PKG_NAME       - 待测包名（如 curl-7.61.1.x86_64）
#   DESKTOP_WHITE  - 桌面白名单内容（base64 编码传入）
#   SERVICE_SKIP   - 需跳过的服务包列表（base64）
#   DO_SERVICE_TEST- 是否执行服务测试（yes/no）

source /opt/ts_runner/ts_common.sh  # 容器内的测试库副本

# 1. 安装
if yum install -y "$PKG_NAME"; then
    echo "INSTALL:PASS"
else
    echo "INSTALL:FAIL:yum install 返回非0"
    exit 0  # 安装失败但仍正常退出，由主脚本收集结果
fi

# 2. 命令测试（检查桌面白名单）
if _is_in_desktop_whitelist "$PKG_NAME"; then
    echo "COMMAND:SKIP:桌面白名单"
else
    # 提取 ELF 可执行文件
    rpm -ql "$PKG_NAME" | grep "/usr/bin/\|/usr/sbin/" > /tmp/cmd.list
    get_elf_executable /tmp/cmd.list /tmp/elf.list
    # 执行命令测试
    if test_command_execute /tmp/logs /tmp/elf.list; then
        echo "COMMAND:PASS"
    else
        echo "COMMAND:FAIL:$(cat /tmp/logs/last_fail_reason)"
    fi
fi

# 3. 服务测试
if [ "$DO_SERVICE_TEST" != "yes" ]; then
    echo "SERVICE:SKIP:Docker容器未启用systemd支持"
elif _is_in_service_skip_list "$PKG_NAME"; then
    echo "SERVICE:SKIP:需特殊配置"
else
    _test_services_in_container  # 内部实现 start/status/stop
fi

# 4. 卸载
if yum remove -y "$PKG_NAME"; then
    echo "REMOVE:PASS"
else
    echo "REMOVE:FAIL:yum remove 返回非0"
fi
```

### 4.4 Dockerfile 模板：`tst_lib/Dockerfile.template`

```dockerfile
# 运行时通过 sed 替换 {{BASE_IMAGE}}
FROM {{BASE_IMAGE}}

# 安装命令测试必需工具
RUN yum install -y strace && yum clean all

# 注入测试库和测试脚本
COPY tst_lib/ts_common.sh /opt/ts_runner/
COPY tst_lib/ts_runner.sh  /opt/ts_runner/run.sh

# 默认入口：执行测试
ENTRYPOINT ["/bin/bash", "/opt/ts_runner/run.sh"]
```

---

## 五、结果汇总设计

### 5.1 容器内结果格式

每个容器退出前写入 `/tmp/result.txt`（通过 Docker volume 映射回宿主机）：

```
SRC_PKG:openssl
BIN_PKG:openssl-1.1.1k.x86_64
INSTALL:PASS
COMMAND:PASS
SERVICE:SKIP:Docker容器未启用systemd支持
REMOVE:PASS
```

### 5.2 宿主机汇总脚本

`ts_aggregate_results()` 收集所有 `$g_workdir/results/*.txt`，生成两份输出：

**报告一：详细逐包结果**（格式兼容现有 `package-command-result-*.txt`）

```
# source-package	binary_package	install	command	service	remove
openssl	openssl-1.1.1k.x86_64	PASS	PASS	SKIP	PASS
curl	curl-7.61.1.x86_64	FAIL	SKIP	SKIP	SKIP
```

**报告二：失败汇总**（新增，按类别分块）

```
========== 测试失败汇总 (2026-06-16 14:30:00) ==========
环境: docker | 并发度: 8 | 待测包总数: 320 | 通过: 305 | 失败: 12 | 跳过: 3

【安装失败】(3)
  foo-1.2.3.x86_64      原因: 依赖 libxxx.so.1 缺失
  bar-doc-2.0.x86_64    原因: 包冲突 conflicts with baz
  qux-0.9.x86_64        原因: 安装超时(>300s)

【卸载失败】(2)
  svc-tool-1.0.x86_64   原因: yum remove 返回非0

【命令测试失败】(7)
  mytool-1.0.x86_64     命令: mytool --version  原因: 退出码127
  netx-2.2.x86_64       命令: netxctl           原因: 段错误 core dumped

【服务测试失败】(0)
  (无)

【跳过项】(3)
  desktop-app-1.0       原因: 桌面白名单, 跳过命令测试
  dbserver-8.0          原因: 含服务包, 需特殊配置
  kernel-tools          原因: Docker容器不支持systemd

=======================================================
```

### 5.3 校验公式

汇总末尾自校验：

```
通过数(305) + 失败数(12) + 跳过数(3) = 待测总数(320)  ✓ 对账通过
```

---

## 六、健壮性设计

| 问题 | 措施 |
|---|---|
| 单容器挂死 | `docker run --timeout` 限制最大运行时间，超时自动 kill |
| 单容器失败 | 容器独立运行，失败不影响其他任务，结果标记为 FAIL |
| 资源耗尽 | `--cpus` 限制 CPU，`--memory` 限制内存 |
| 容器残留 | `docker run --rm` 保证容器退出后自动删除 |
| 镜像膨胀 | 基础镜像构建后缓存，所有容器共用同一层 |
| 磁盘写满 | 按包名分目录存放日志 (`$g_workdir/logs/<pkg_name>/`)；默认仅保留失败日志 |
| Docker 不可用 | 脚本启动时检查 `docker info`，不可用时提示安装 |
| 信号中断 | `trap cleanup EXIT` 确保 Ctrl+C 时清理所有残留容器 |

---

## 七、与现有代码的关系

```
现有代码                       新增代码
───────────                    ──────────
ts_common.sh  ←───复用────  ts_docker.sh
  │                            │
  │ test_package_command()     │ ts_docker_build_base_image()
  │ test_command_execute()     │ ts_docker_run_one()
  │ get_elf_executable()       │ ts_aggregate_results()
  │ get_ts_release_type()      │
  │ test_single_rpm_install()  │
  │                            │
command-execute-whitelist.sh   command-execute-docker.sh
  (不变，继续在QEMU跑)          (新增，Docker并行)
```

**复用方式**：`ts_runner.sh`（容器内脚本）通过 `docker cp` 将 `ts_common.sh` 注入容器后 `source`，不修改原文件。新增的 `ts_docker.sh` 由主脚本 `source`。

---

## 八、实施步骤

### 阶段一：基础框架（约 200 行）

1. 创建 `tst_lib/ts_docker.sh`，实现：
   - `ts_docker_get_base_image()` — 版本→镜像映射
   - `ts_docker_build_base_image()` — 构建带 strace 的镜像
   - `ts_docker_run_one()` — 单容器启动与等待
   - 信号量并发控制（3 个函数）
2. 创建 `tst_lib/Dockerfile.template` 模板

### 阶段二：容器内测试脚本（约 150 行）

3. 创建 `tst_lib/ts_runner.sh`，复用 `ts_common.sh` 实现：
   - 安装逻辑（含 module 包特殊处理）
   - 命令测试逻辑（桌面白名单判断 + ELF 提取 + `test_command_execute`）
   - 服务测试逻辑（服务识别、skip 判断、start/status/stop）
   - 卸载逻辑

### 阶段三：主入口脚本（约 150 行）

4. 创建 `testcase/command-execute-docker.sh`，实现：
   - 参数解析（3 个位置参数 + 可选参数）
   - Docker 环境检查
   - 主循环：逐个包启动容器，信号量控制并发
   - 结果收集与汇总
   - cleanup trap

### 阶段四：结果汇总与报告（约 120 行）

5. 在 `ts_docker.sh` 中实现 `ts_aggregate_results()`：
   - 读取所有 `results/*.txt`
   - 生成详细 TSV 报告
   - 生成分类失败汇总报告
   - 输出对账校验行

### 阶段五：测试与文档（约 80 行注释）

6. 用一小批包（5-10 个）做端到端验证
7. 完善脚本内注释（解释 WHY，标注坑点）
8. 在 `CODEBUDDY.md` 中补充使用说明

---

## 九、使用方式（预期）

```bash
# 基本用法：并发 4 个容器
./testcase/command-execute-docker.sh \
    testcase/ocs-pkgs.list \
    testcase/desktop-white.pkg \
    testcase/service-white.pkg

# 高并发 + 启用服务测试
DO_SERVICE_TEST=yes ./testcase/command-execute-docker.sh \
    -j 16 \
    --timeout 900 \
    --cpu-limit 2 \
    --memory-limit 1g \
    testcase/pkg-to-test.list \
    testcase/desktop-white.pkg \
    testcase/service-white.pkg
```
