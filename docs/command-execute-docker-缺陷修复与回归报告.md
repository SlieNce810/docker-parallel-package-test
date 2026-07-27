# command-execute 缺陷修复与回归测试报告

> 生成时间: 2026-07-27
> 测试环境: Windows + Docker Desktop (WSL2, Ubuntu 22.04) | 镜像 opencloudos9-minimal + systemd
> 修复范围: 缺陷1、缺陷2、偏差A、偏差B，共 4 项，4 个独立 commit

---

## 一、修复内容总览（每个修复 → 冒烟测试 → 一个 commit）

| # | 类型 | 问题 | commit |
|---|---|---|---|
| 1 | 缺陷2 | 容器超时/崩溃(无/残缺 result.txt)被误判为 PASS，对账数值平衡但语义错误 | `71d5319` |
| 2 | 缺陷1 | `--service-test` 形同虚设，start/status/stop 分支是死代码 | `71f47ef` |
| 3 | 偏差A | runner 与 ts_common.sh 各维护一套命令判定策略，已漂移，未"复用" | `7b74a36` |
| 4 | 偏差B | 命令测试失败明细仅记命令路径，不区分 core dump/缺库等，与验收示例不符 | `9dfc53e` |

### 1. 缺陷2：结果缺失不再误判为通过

- **前**：`ts_aggregate_results` 把缺失/UNKNOWN 步骤既不当 FAIL 也不当 SKIP，最终落入 pass。容器超时或异常退出(无/残缺 result.txt)的包被误判通过，`通过+失败+跳过=总数` 数值平衡但语义错误。
- **后**：按执行顺序(install>command>service>remove)将每个包归入**首个失败/缺失步骤**类别。FAIL=真实失败，UNKNOWN=容器未产出结果(记"容器超时或异常退出")。每个包只归一类，**各类失败计数之和 = 失败总数**(与验收示例 3+2+7+0=12 一致)。
- **冒烟**：6 包(1 无结果/1 残缺/1 安装失败/2 白名单) → 通过1+失败3+跳过2=6，对账通过；原被误判为通过的 pkgB/pkgC 正确归入安装失败/命令测试失败。

### 2. 缺陷1：--service-test 真正以特权+systemd 容器执行

- **前**：`--service-test` 只设了 `DO_SERVICE_TEST=yes` 环境变量，但容器仍以 `bash` 启动、无 init，runner 的 `/run/systemd/system` 恒为假，start/status/stop 分支永远进不去 → 服务测试永远 SKIP，"可测服务须给出 start/status/stop 结论"无法达成。
- **后**：
  - `Dockerfile.template` 增加 `systemd`，使镜像具备 init(需求4 "带 init 的镜像"方案)。
  - `DO_SERVICE_TEST=yes` 时走 `_ts_docker_run_service_mode`：detached `--entrypoint /sbin/init` 让 systemd 作 PID 1，等待 `is-system-running` 进入 running/degraded 后 `docker exec` 跑 runner。
  - 容器内挂载 `/tmp` → `/pkgtest`：systemd(PID1) 会挂 tmpfs 到 `/tmp` 遮蔽 bind mount(实测导致 runner.sh 不可见、exit 127)，`/pkgtest` 不受影响。
- **关键技术抉择**：选 detached+exec 而非后台 `&`，因 systemd 必须作 PID 1 才能引导(实测后者报 "Couldn't find an alternative telinit implementation to spawn")。
- **局限**(已写入文档 2.2)：需 `--privileged --cgroupns=host -v /sys/fs/cgroup:rw`；WSL2 下通常仅达 degraded 但仍可启停服务；systemd 完全不可用时 runner 自动降级 SKIP。
- **冒烟**：默认模式 rsyslog 回归不变(SERVICE:SKIP:未启用)；服务模式 rsyslog `systemd=running`、`SERVICE:PASS (rsyslog.service:PASS)`，死代码激活。

### 3. 偏差A：抽取共享命令判定库，两路径复用

- **前**：`runner_in_container.sh`(Docker) 与 `ts_common.sh::test_command_execute`(QEMU) 各维护一套命令可执行性判定策略，已漂移(runner 缺 realpath 检查、timeout 无 SIGKILL 等)，违反需求1 "复用 ts_common.sh 已有判定逻辑"。
- **后**：新增 `tst_lib/ts_cmd_check.sh`，纯函数库，导出 `ts_cmd_check_one(cmd,workdir,tag)` 返回 0/1 并设置 `TS_CMD_REASON`。无框架依赖，兼容宿主机(/proc 可写)与容器(只读)。两路径均 source 它，原 AAA..NNN if/elif 链收敛为一处实现。
- **冒烟**：QEMU 路径 `/bin/ls` PASS、断链 FAIL(符号链接目标不存在)，返回码正确；Docker 默认模式 rsyslog `COMMAND:PASS`(runner 正确 source 库)；服务模式不变；`_test_service.sh` 三场景 SKIP 正确。

### 4. 偏差B：命令测试失败按命令逐条输出原因

- **前**：命令失败明细仅 `COMMAND:FAIL:n/m 失败: cmd1 cmd2`(命令路径)，不区分 core dump/缺库/exec失败，与验收示例 `命令: X 原因: 段错误 core dumped` 不符。
- **后**：runner 失败时记录 `cmd|reason` 到 cmd_fail.list，`COMMAND:FAIL` 拼为 `cmd|reason;;cmd|reason`；`ts_aggregate_results` 解析后按命令逐条输出 `<bin> 命令: <cmd> 原因: <reason>`(N 仍为包数，明细为逐命令行)。用 `|| [ -n "$_entry" ]` 处理末行无换行(tr 转换后最后一项常缺尾换行，会被 `while read` 丢弃)。老格式退化为单行，向后兼容。
- **冒烟**：合成 1 包 2 命令失败(core dump + 缺库)→ 命令测试失败(1) 下两条逐命令明细，通过1+失败2+跳过0=3 对账通过。

---

## 二、全量回归测试结果

### 非容器测试(快速、确定性)

| 用例 | 验证点 | 结果 |
|---|---|---|
| 8 个脚本 `bash -n` | 语法 | 全部 OK |
| 缺陷2 合成(6 包) | UNKNOWN→FAIL、各类计数之和=失败、对账 | 通过1+失败3+跳过2=6 对账通过 ✅ |
| 偏差B 合成(3 包) | 逐命令原因输出、对账 | 2 命令明细(core dump+缺库) 对账通过 ✅ |
| 偏差A QEMU 路径 | test_command_execute 复用共享库 | /bin/ls PASS、断链 FAIL(符号链接目标不存在) ✅ |

### 容器测试(真实 E2E)

| 用例 | 验证点 | 结果 |
|---|---|---|
| test_single.sh(tree) | 默认模式、独立挂载模型、lib 挂载 | INSTALL/COMMAND/REMOVE PASS、SERVICE SKIP(无 unit) ✅ |
| smoke_defect1 默认模式(rsyslog) | 默认模式回归 | COMMAND:PASS、SERVICE:SKIP:未启用 ✅ |
| smoke_defect1 服务模式(rsyslog) | --service-test 真实启停服务 | systemd=running、SERVICE:PASS (rsyslog.service:PASS) ✅ |
| _test_service.sh 三场景 | 白名单/默认/无systemd 降级 | chrony SKIP:需特殊配置、rsyslog SKIP:未启用、rsyslog SKIP:容器无systemd ✅ |
| test_full.sh(3 包) | 普通包/桌面白名单/服务白名单 | wget PASS、at-spi2-core SKIP(桌面白名单)、chrony SKIP(服务包)；汇总 PASS=1 FAIL=0 SKIP=2 ✅ |

**回归结论**：4 项修复全部通过，未引入回归；服务测试从"永远 SKIP"变为"可真实给出 start/status/stop 结论"，同时保留降级 SKIP 能力。

---

## 三、性能对比

### 3.1 修复前后(本任务)

本任务 4 项修复均为**正确性/健壮性**修复，不改变默认并行路径的执行特征(信号量、`docker run`、命令判定策略语义不变)：

- **默认路径吞吐**：修复前后基本一致(偏差A 仅多一次 `source`，可忽略)。
- **--service-test 路径**：为新增可达功能，单容器多一次 systemd 引导(约 +5~10s)，属 opt-in，默认关闭，不影响默认路径。

> 即：修复前后的性能差距 ≈ 0(默认路径)，修复带来的是**结果可信度**而非速度。

### 3.2 Docker 并行 vs 串行(本技术带来的提升，实测)

同一批 6 个轻量包(tree/jq/less/nano/bc/cpio)，单容器 `--cpus 1 --memory 512m --timeout 150`：

| 方案 | 耗时 | 通过/失败/跳过 | 加速比 |
|---|---|---|---|
| 串行(-j 1) | **126s** | 6/0/0 | 1.00x (基线) |
| 并行(-j 4) | **72s** | 6/0/0 | **1.75x** |

- 节省 54s，墙钟下降 **43%**；两轮对账均通过。
- 与项目既有性能报告(`docs/command-execute-docker-性能对比报告.md`，-j3 vs 串行 1.44x)量级一致；并发度越高、批量越大，加速比越趋近并发度上限(受单容器 yum install 耗时方差与容器启动开销制约)。

---

## 四、为什么这么做 / 为什么选这个技术

### 4.1 为什么用 Docker 并发替代 QEMU 串行

| 维度 | QEMU 串行(原方案) | Docker 并发(本方案) |
|---|---|---|
| 启动开销 | VM 整机启动，秒级~十秒级 | 容器秒级启动，且镜像缓存复用 |
| 并发扩展 | 单 VM 内串行，难横向扩展 | 每包一容器，`-j N` 信号量自由扩展 |
| 隔离 | 共享同一 VM，单包异常污染后续 | 容器级隔离，单包失败不影响其他(子shell+`\|\|true`+令牌释放) |
| 资源利用率 | 单 VM 资源固定，空闲浪费 | CPU/内存按容器配额(`--cpus/--memory`)，密度高 |
| 反馈速度 | 全量串行耗时长 | 并行缩短墙钟(实测 1.75x) |

**结论**：Docker 的容器级隔离 + 轻量启动 + 可配额资源，天然适配"每包独立 install→command→service→remove"的批量 CI 场景，是 QEMU 串行方案的直接升级。

### 4.2 为什么服务测试用 "detached --entrypoint /sbin/init + docker exec"

- systemd 必须作 PID 1 才能引导：后台 `&` 方式(非 PID1)实测报 "Couldn't find an alternative telinit implementation to spawn"，无法启停服务。
- detached + exec 方案：`docker run -d --entrypoint /sbin/init` 让 systemd 作 PID 1，宿主机轮询就绪后 `docker exec` 跑 runner，runner 的 `systemctl start/is-active/stop` 才真正生效。
- 须 `--privileged --cgroupns=host -v /sys/fs/cgroup:rw` 透传 cgroup；镜像须含 systemd(Dockerfile 已装)。
- 兼容降级：systemd 不可用时 runner 自动 `SERVICE:SKIP:容器无systemd运行`，不计失败，满足需求4 "不具备条件时标记 skipped"。

### 4.3 为什么挂载 /pkgtest 而非 /tmp

- systemd 作 PID 1 会自动挂 tmpfs 到 `/tmp`，遮蔽 `/tmp` 下的 bind mount(runner.sh/result.txt 不可见，实测 exit 127)。
- `/pkgtest` 不在 systemd 自动挂载列表，bind mount 稳定可见；默认模式(无 systemd)同样适用，统一路径降低分支。

### 4.4 为什么抽取 ts_cmd_check.sh 共享库

- 两路径(QEMU `test_command_execute` 与 Docker runner)原本各写一套判定策略，**已漂移**(runner 缺 realpath 检查、timeout 无 SIGKILL)，维护时易改一漏一。
- 抽成纯函数库后，策略单点维护，两路径 source 同一份，彻底消除漂移；库无框架依赖，可在最小容器内独立运行。

### 4.5 为什么每个包只归一个失败类别

- 验收示例 `3+2+7+0=12=失败总数` 表明：每个失败包归入**首个失败步骤**对应类别(按 install>command>service>remove)，各类计数之和 = 失败总数，对账才有意义。
- 否则一个包(如容器中途崩溃致多步骤 UNKNOWN)会被多类重复计数，破坏对账。

---

## 五、提升总结

1. **结果可信度**：超时/崩溃的包不再被误判通过(缺陷2)；服务测试从死代码变为真实 start/status/stop 结论(缺陷1)。
2. **可维护性**：命令判定策略单点维护，消除两路径漂移(偏差A)。
3. **可观测性**：命令失败按命令逐条给出 core dump/缺库/exec失败 等原因(偏差B)，定位更快。
4. **性能**：Docker 并行实测 1.75x(-j4 vs -j1)，墙钟下降 43%；批量越大并发度越高，加速比越趋近并发上限。
5. **健壮性**：单容器失败隔离、容器级超时与 CPU/内存配额、按包分目录日志、自动清理无残留。
