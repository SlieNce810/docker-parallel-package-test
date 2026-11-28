# PR#4 借鉴落地与验收核对报告

> 生成时间: 2026-07-27
> 背景: 对比 gitee PR#4(opencloudos-testing/yum-ci-pkg-test#4, 杨锐) 的实现，挑选可借鉴点落地到本仓库，逐任务实现+冒烟+提交，并核对原始需求与验收标准。

---

## 一、PR#4 对比结论与借鉴取舍

| 维度 | PR#4 做法 | 本仓库原状 | 是否借鉴 | 说明 |
|---|---|---|---|---|
| 复用 ts_common.sh 判定逻辑 | 直接调用 test_command_execute 等(依赖上游 common.sh 自动 source ts_common.sh) | 偏差A 抽 ts_cmd_check.sh 共享库 | 不改 | 本仓库 tst_common 较旧、common.sh 不自动 source ts_common.sh，PR 的复用模型在本 fork 不适用；偏差A 已实现"一处策略两路径复用"，满足需求1 |
| core_pattern 主机污染防护 | TST_COMMAND_SKIP_CORE_PATTERN_WRITE=1 跳过容器内写入 | 特权服务模式会写宿主机 core_pattern(多容器互相踩) | **借鉴(任务1)** | 真实缺陷 |
| 模板 unit(@) 跳过 | case *@.* 跳过 | 直接 start 模板单元会误判 FAIL | **借鉴(任务2)** | 真实缺陷 |
| 包过滤(debuginfo/i386/livepatch) | awk 过滤+去重 | 无过滤 | **借鉴(任务3)** | 减噪提效 |
| set -o pipefail | worker 用 pipefail | runner 仅 set -e | **试后回退** | pipefail 会破坏 ts_cmd_check_one 的 strace ELF 检查(in-process 调用，strace 退出码污染管道；PR 在子shell 调 test_command_execute 故无此问题)，回退 |
| Docker label 清理 | 按 run_id label 精确清理 | 静态名字前缀(会误删其他轮次容器) | **借鉴(任务4)** | 真实缺陷 |
| worker on_exit trap | 崩溃写残缺结果 | 聚合侧 UNKNOWN->FAIL 兜底(缺陷2) | 不改 | 缺陷2 已在聚合侧覆盖，trap 增量价值有限 |
| 逐命令失败原因 | 笼统 "one or more failed" | 偏差B 逐命令 core/缺库 原因 | 不改(本仓库更优) | — |
| --image 必填 / auto 服务模式 / --repo-dir | 有 | 镜像自动识别 / --service-test 开关 | 不改 | 本仓库镜像自动识别更友好；服务模式开关已够用 |
| 结果缺失双保险 | worker trap + 入口 synthetic_result | 聚合 UNKNOWN->FAIL(缺陷2) | 不改 | 单点兜底已验证充分 |

**结论**: 落地 4 项真实改进(任务1-4)，1 项(pipefail)实测回归后回退，其余因不适用或本仓库已更优而不改。

---

## 二、落地任务清单(每任务: 实现 -> 冒烟 -> 一个 commit)

### 任务1: core_pattern 主机污染防护 (commit: core_pattern 守卫)
- **改动**: `ts_cmd_check.sh` 的 core_pattern 写入加 `if [ "${TST_COMMAND_SKIP_CORE_PATTERN_WRITE:-0}" != "1" ]` 守卫；`runner_in_container.sh` 设 `export TST_COMMAND_SKIP_CORE_PATTERN_WRITE=1`。
- **冒烟数据**: 服务模式 rsyslog 运行前后宿主机 `/proc/sys/kernel/core_pattern` 不变(此前遗留的 `/pkgtest/logs/...core` 污染值证明 bug 曾存在)；直调 ts_cmd_check_one 确认守卫生效。

### 任务2: 模板 unit(@) 跳过 (commit: 服务测试跳过模板单元)
- **改动**: `runner_in_container.sh` 服务测试循环用 `case "$unit" in *@.*) 跳过+记 SKIP`；实例单元(getty@tty1.service)正常测；全部为模板时 `SERVICE:SKIP:全部为模板单元`。
- **冒烟数据**: 
  - 模式识别: getty@.service/serial-getty@.service/user@.service -> 模板(跳过)；getty@tty1.service/rsyslog.service -> 正常测试。
  - 回归: rsyslog(普通 service) `SERVICE:PASS`。
  - 真实: systemd 包内 `autovt@.service`/`blockdev@.target`/`container-getty@.service` 正确跳过(非 FAIL)。

### 任务3: 包过滤 (commit: 过滤 debuginfo 等)
- **改动**: `command-execute-docker.sh` do_test 用 awk 过滤 `-debuginfo-`/`-debugsource-`/`*.i386~i686`/`livepatch-kernel-` 并去重，生成过滤清单供并发主循环与汇总共用(被过滤包不计入对账)。
- **冒烟数据**: 合成列表(tree+debuginfo+debugsource+i386+i686+livepatch+重复tree) 过滤后仅 `tree+jq`；端到端 3 包(tree+foo-debuginfo+livepatch-kernel) 过滤为 1，TSV 仅 `tree PASS PASS SKIP PASS`，`通过1+失败0+跳过0=1` 对账通过。

### 任务4: Docker label 清理 (commit: 容器加 run_id label)
- **改动**: `command-execute-docker.sh` 每轮生成 `g_run_id`(时间戳+pid)并 export；`ts_docker.sh` 两种 docker run 都加 `--label yum-ci.run=$g_run_id`；`cleanup_containers` 优先按 label 精确清理(退回名字前缀)。
- **冒烟数据**: 起一个 foreign label 容器(`yum-ci.run=FOREIGN_RUN`)后跑真实用例，用例 cleanup 后 **foreign 容器存活**(未被误删)，本轮容器无残留；tree `COMMAND:PASS` 回归正常。

### (回退) pipefail 试验
- **过程**: 给 runner 加 `set -o pipefail` + 对 grep/xargs 加 `|| true` 守卫。
- **回归**: rsyslog 由 `COMMAND:PASS` 变 `COMMAND:FAIL(ELF exec 跟踪失败)`——pipefail 使 `strace|head|grep` 把 strace 退出码(被跟踪命令退出码)计入管道结果，破坏 ts_cmd_check_one 策略6。PR 无此问题因其 `test_command_execute` 在子shell 跑、不继承 pipefail；本仓库 in-process source 故受影响。
- **处置**: 回退 pipefail 与守卫，runner 恢复 `set -e`(无 pipefail)，rsyslog 恢复 PASS。

---

## 三、验收核对(期望功能改进 1-6 / 验收标准 1-3)

### 期望功能改进

| # | 要求 | 状态 | 证据 |
|---|---|---|---|
| 1 | 独立新脚本 command-execute-docker.sh，不破坏现有用例，复用 ts_common.sh 判定逻辑与结果格式 | ✅ | 独立于 command-execute-whitelist.sh；偏差A 抽 ts_cmd_check.sh 两路径(QEMU/Docker)复用判定策略；结果 TSV 格式与 package-command-result-*.txt 一致 |
| 2 | 3 个参数(待测包列表/桌面白名单/服务白名单) | ✅ | do_test 解析 3 个位置参数 + 可选 -j/--timeout/--cpu-limit/--memory-limit/--service-test/--output-dir |
| 3 | Docker 并发: OpenCloudOS 基础镜像; 每包独立容器 install->command->service->remove; -j N; 自动销毁不残留 | ✅ | ts_docker_get_base_image 按 /etc/os-release 选镜像; ts_docker_run_one 每包一容器; fifo 信号量 -j N; 默认模式 --rm + 服务模式 docker rm -f + trap cleanup(任务4 按 label 精确清理) |
| 4 | 服务测试细化: rpm -ql grep .service/.socket/.target; start/status(active)/stop; 特殊服务跳过+原因; 环境约束文档化, 不具备条件 SKIP | ✅ | runner 服务识别+start/is-active/stop; SERVICE:SKIP:需特殊配置; docs 2.2 写明 privileged+/sbin/init 方案与局限(WSL2 degraded/降级 SKIP); 任务2 增模板单元跳过 |
| 5 | 结果汇总为总报告, 格式与 package-command-result-*.txt 一致 | ✅ | ts_aggregate_results 产 6 列 TSV(source/binary/install/command/service/remove) |
| 6 | 健壮性: 单容器失败不影响其他; 容器级超时+CPU/内存可配; 按包名分目录日志 | ✅ | 子shell+\|\|true+令牌释放隔离; --timeout/--cpu-limit/--memory-limit; $log_root/$pkg/ 分目录 |

### 验收标准

| # | 要求 | 状态 | 证据 |
|---|---|---|---|
| 1 | 功能正确: 3 参数; 桌面白名单跳过命令; 服务包特殊处理; 普通包全流程 | ✅ | test_full.sh: wget(普通)全流程 PASS; at-spi2-core(桌面白名单) COMMAND:SKIP; chrony(服务包) SERVICE:SKIP:需特殊配置; 汇总 PASS=1 FAIL=0 SKIP=2 |
| 2 | 服务测试结论: 可测服务 start/status/stop; 不可测标记 skipped+原因, 不误判 fail | ✅ | rsyslog --service-test `SERVICE:PASS (rsyslog.service:PASS)`(systemd=running, start/is-active/stop 真实执行); chrony `SKIP:需特殊配置`; 无 systemd 时 `SKIP:容器无systemd运行`; 模板单元 `SKIP(模板)`——均非 FAIL |
| 3 | 失败清单分类(安装/卸载/命令/服务失败/跳过项), 每类含包名+原因, 通过+失败+跳过=总数 对账 | ✅ | ts_aggregate_results 五类输出; 缺陷2 保证每包归首个失败步骤(各类之和=失败); 偏差B 命令失败逐条 `命令: <cmd> 原因: <reason>`; 合成用例 通过1+失败3+跳过2=6 对账通过; 输出格式与示例一致 |

### 输出格式核对(对照验收示例)
```
========== 测试失败汇总 (2026-07-27 ...) ==========
环境: docker | 并发度: 8 | 待测包总数: 6 | 通过: 1 | 失败: 3 | 跳过: 2
【安装失败】(2) ... 原因: ...
【卸载失败】(0) (无)
【命令测试失败】(1) pkgX 命令: /usr/bin/mytool 原因: 段错误 core dumped
【服务测试失败】(0) (无)
【跳过项】(2) ...
通过(1) + 失败(3) + 跳过(2) = 待测总数(6)  对账: 通过
=======================================================
```
格式与验收示例一致(本仓库额外提供逐命令原因，优于示例)。

---

## 四、提交记录

| commit | 内容 |
|---|---|
| core_pattern 守卫 | 任务1: 容器内跳过 core_pattern 写入 |
| 服务测试跳过模板单元 | 任务2: 模板@跳过 |
| 过滤 debuginfo 等 | 任务3: 包过滤 |
| 容器加 run_id label | 任务4: 精确清理 |

> 前置修复(缺陷1/2、偏差A/B) 见 `docs/command-execute-docker-缺陷修复与回归报告.md`。

## 五、结论

- 4 项 PR#4 借鉴点已落地并冒烟验证，1 项(pipefail)实测回归后回退。
- 原始期望功能改进 1-6 全部满足，验收标准 1-3 全部通过。
- 相对 PR#4 的互补优势保留: 逐命令失败原因(偏差B)、严格对账(各类之和=失败)、镜像自动识别、OpenCloudOS 真实容器验证。
