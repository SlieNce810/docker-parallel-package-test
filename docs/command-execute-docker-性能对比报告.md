# command-execute-docker 性能对比报告

> 生成时间: 2026-07-26
> 测试环境: Windows + Docker Desktop (WSL2, Ubuntu 22.04) | 镜像 opencloudos9-minimal

## 一、完成的任务清单

| 任务 | 说明 | commit |
|---|---|---|
| 任务1 | 重构 ts_docker_run_one 去除内联逻辑，改挂载独立 runner 脚本 | 2b8ab2f |
| 任务2 | 新增主入口 command-execute-docker.sh（参数解析+并发主循环+cleanup） | ea5e038 |
| 任务3 | 实现 ts_aggregate_results 分类失败汇总与对账 | 8649bc7 |
| 任务4 | 服务测试细化（systemd 可选方案，start/status/stop） | 991ca2e |
| 任务5 | 健壮性补强（超时生效、cleanup trap 提前、失败隔离） | 8996401 |
| 任务6 | 端到端验证 + 文档 + 性能对比 | （本次） |

## 二、各任务测试结果（实测）

### 任务1：去重重构
- 语法检查：ts_docker.sh / runner_in_container.sh 均 exit=0
- 单包验证（curl）：安装→命令→服务→卸载全流程通过，result.txt 格式正确

### 任务2：主入口 + runner 补丁
- 单包 curl：INSTALL:PASS / COMMAND:PASS / SERVICE:SKIP / REMOVE:PASS

### 任务3：分类失败汇总（4 场景构造数据）
```
待测包总数: 4 | 通过: 1 | 失败: 1 | 跳过: 2
【安装失败】(1) badpkg-notexist 原因: No package available
【跳过项】(2) at-spi2-core(桌面白名单) / chrony(含服务包)
通过(1) + 失败(1) + 跳过(2) = 待测总数(4)  对账: 通过
```

### 任务4：服务测试三场景
| 场景 | 结果 |
|---|---|
| chrony（服务白名单） | SERVICE:SKIP:需特殊配置 |
| rsyslog（默认） | SERVICE:SKIP:未启用服务测试 |
| rsyslog（--service-test） | SERVICE:SKIP:容器无systemd运行 |

### 任务5：健壮性
- 超时生效：curl 17s 完成（timeout=10s 保护未卡死）
- 并发隔离：3 包并发全部 INSTALL=PASS
- 无残留：残留容器数 0

## 三、端到端性能对比（实测）

### 测试条件
- 待测包：tree bc less unzip gzip tar（6 个轻量包）
- 单容器：--cpus 1 --memory 512m --timeout 120
- 镜像：ocs-pkg-test:latest（基于 opencloudos9-minimal + strace）

### 实测结果
| 方案 | 耗时 | 包数 |
|---|---|---|
| Docker 并发 (-j 3) | **81s** | 6 |
| 串行基线（逐个容器） | **117s** | 6 |
| **加速比** | **1.44x** | |

### 汇总报告（自动生成）
```
环境: docker | 并发度: 3 | 待测包总数: 6 | 通过: 5 | 失败: 0 | 跳过: 1
通过(5) + 失败(0) + 跳过(1) = 待测总数(6)  对账: 通过
```

### 加速比偏低原因分析
6 包 / -j3 的加速比仅 1.44x，主要原因：
1. **包数太少**：6 包只够 2 轮并发，启动开销占比大
2. **yum 仓库 IO 竞争**：3 个容器同时 yum install 竞争同一仓库带宽
3. **容器启动开销**：每个容器约 1-3s 启动，6 包共 6 次启动

包数增多时，并发优势会更充分（启动开销被摊薄）。

## 四、生产环境估算（320 包）

> 以下为估算，非实测。基于单包平均耗时外推。

| 方案 | 估算耗时 | 说明 |
|---|---|---|
| QEMU 串行（原方案） | ~13 小时 | 320 包 × ~2.5 min/包，含 QEMU 虚拟化开销 |
| Docker 并发 -j 8 | ~2-3 小时 | 容器内单包更快（无虚拟化），并发 8 路 |
| **估算加速比** | **5-8x** | 受 yum 仓库 IO 瓶颈限制，-j 超过仓库承载后边际递减 |

**注意**：QEMU 串行方案无法在本环境实测（需 OCS QEMU 镜像）。上表 QEMU 数据为基于单包耗时的理论估算。实测对比仅限"Docker 并发 vs Docker 串行"（第三部分）。

## 五、复现步骤

### 1. 构建镜像
```bash
wsl --cd /home/mofan/01_openSource/yum-ci-pkg-test -- bash tests/_build_image.sh
```

### 2. 单包验证
```bash
wsl --cd /home/mofan/01_openSource/yum-ci-pkg-test -- bash tests/test_single.sh curl
```

### 3. 聚合逻辑验证（构造数据，不依赖 docker）
```bash
wsl --cd /home/mofan/01_openSource/yum-ci-pkg-test -- bash tests/_test_aggregate.sh
```

### 4. 服务测试验证
```bash
wsl --cd /home/mofan/01_openSource/yum-ci-pkg-test -- bash tests/_test_service.sh
```

### 5. 健壮性验证
```bash
wsl --cd /home/mofan/01_openSource/yum-ci-pkg-test -- bash tests/_test_robust.sh
```

### 6. 端到端性能对比
```bash
wsl --cd /home/mofan/01_openSource/yum-ci-pkg-test -- bash tests/_test_e2e_perf.sh
```

### 7. 正式使用（通过主入口）
```bash
wsl --cd /home/mofan/01_openSource/yum-ci-pkg-test -- \
    bash testcase/command-execute-docker.sh -j 4 \
    <包列表> <桌面白名单> <服务白名单>
```

## 六、局限说明

1. **服务测试**：minimal 镜像无 systemd（`/sbin/init` 缺失），服务测试默认全部 SKIP。
   如需真实服务测试，需换含 systemd 的完整镜像 + `--privileged --cgroupns=host`，并在容器内启动 init。
2. **CRLF 行尾**：Windows 编辑的脚本需 `sed -i 's/\r$//'` 修复，否则容器内 bash 报错。
3. **性能瓶颈**：yum 仓库并发 IO 是主要瓶颈，`-j` 超过仓库承载后加速比不再提升。
4. **QEMU 对比**：本环境无 OCS QEMU 镜像，QEMU 串行数据为估算，非实测。

---

## 七、物理机锁频对比测试（2026-11-28，T490）

> 本节为物理机锁频、固定镜像源后的新一轮实测数据，用于精确量化 **repodata 缓存优化** 与 **并发扩展曲线**。

### 7.1 测试环境与变量控制

- **宿主机**：ThinkPad T490 | Ubuntu 26.04.1 LTS（Linux `7.0.0-44-generic`）| Docker `29.9.3` | 14 GiB RAM | NVMe SSD
- **CPU 与锁频控制**（测试前后均校验一致）：
  - `Intel(R) Core(TM) i7-8665U`（4 核 8 线程）
  - `cpupower frequency-set -g performance -d 1900MHz -u 1900MHz` + `intel_pstate/no_turbo=1`（全程锁定 1.90 GHz 基础频、禁用睿频，消除热降频与调频抖动）
- **镜像与参数**：`ocs-pkg-test:latest`（基于 `opencloudos9-minimal`），`--mirror tencent`，单容器 `--cpus 1 --memory 512m --timeout 180`

### 7.2 实验 A：repodata 缓存优化 A/B 对比（6 包：`tree jq less nano bc cpio`）

| 测试模式 | 并发度 | 墙钟耗时 | 对比 `--no-cache` | 对比有缓存 `-j1` | 结果与对账 |
|---|---|---|---|---|---|
| 无缓存（`--no-cache`，每容器独立拉取元数据） | `-j 4` | **94.51 s** | 1.00x (基线) | - | 6/6 PASS 对账通过 |
| 含首次预热（`--refresh-cache` + 6 包） | `-j 4` | **38.84 s** | **2.43x**（**-58.9%**） | - | 6/6 PASS 对账通过 |
| 复用预热缓存（`--cache-dir`） | `-j 4` | **15.94 s** | **5.93x**（**-83.1%**） | **2.75x**（**-63.7%**） | 6/6 PASS 对账通过 |
| 复用预热缓存（串行基线） | `-j 1` | **43.88 s** | - | 1.00x (基线) | 6/6 PASS 对账通过 |

**分析**：无缓存模式下每容器需重复拉取 ~40 MB 元数据，即使在 `-j4` 并发下也耗时 94.51 s；引入宿主机单次预热 + 容器只读挂载 `cp -a` 后，单次首跑即降至 38.84 s（-58.9%），复用缓存时仅需 15.94 s（-83.1%）。

### 7.3 实验 B：20 个未预装包并发扩展曲线（锁频 1.90 GHz + 预热缓存）

- **待测包清单**（均不在 `ocs-pkg-test:latest` 基础镜像与桌面白名单内，完整走完 `yum install → ELF 命令校验 → yum remove`）：
  `tree jq nano bc cpio zip unzip which xz bzip2 time wget lsof mtr dos2unix patch attr ethtool lz4 pigz`

| 并发度 | 墙钟耗时 | 加速比（vs `-j1`） | 耗时降幅 | 结果与对账 |
|---|---|---|---|---|
| `-j 1`（串行基线） | **119.28 s** | 1.00x | 基线 | 20/20 PASS 对账通过 |
| `-j 2` | **56.31 s** | **2.12x** | **-52.8%** | 20/20 PASS 对账通过 |
| `-j 4`（对应 4 物理核） | **38.95 s** | **3.06x** | **-67.3%** | 20/20 PASS 对账通过 |
| `-j 8`（对应 8 逻辑线程） | **34.58 s** | **3.45x** | **-71.0%** | 20/20 PASS 对账通过 |

**拐点分析**：
1. `-j1 → -j2` 获得 **2.12x** 提速（-52.8%），略超线性源于 RPM 下载等待与本地容器启停/解压计算重叠；
2. `-j4` 与 4 物理核匹配，提速达 **3.06x**（-67.3%）；
3. `-j4 → -j8` 从 38.95 s 降至 34.58 s，边际收益明显收窄——受限于 4 物理核超线程资源共享、OverlayFS 层与 RPM 数据库写入竞争。

### 7.4 物理机全量端到端与服务测试验证

- 在上述同台 T490 物理机（Linux 7.0 + Docker 29.9.3）上执行 `bash tests/run_all.sh --docker`，离线回归（11/11 PASS）、镜像构建、容器 PID 1 `systemd` 引导（`running`）、服务三分支、`--service-test` 真实 `rsyslog` 服务启停（`8.850 s`，`PASS  PASS  PASS  PASS`）及失败日志保留均全部通过。
