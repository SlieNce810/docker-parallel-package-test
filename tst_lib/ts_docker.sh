#!/bin/bash
# Docker 工具函数库
# 提供：基础镜像构建、repodata 缓存预热、单容器测试执行、并发控制、结果汇总
#
# 约定：
#   - 所有函数使用 ts_docker_ 前缀，避免与 ts_common.sh 冲突
#   - 全局变量使用 g_docker_ 前缀
#   - 本文件需要先 source tst_common/lib/common.sh（获得 msg/err 等日志函数）

# ============================================================
# 全局状态
# ============================================================
# 基础镜像 tag，构建后缓存，避免重复构建（可通过 DOCKER_TEST_IMAGE 覆盖）
g_docker_image_tag="${DOCKER_TEST_IMAGE:-ocs-pkg-test:latest}"
# 镜像是否已构建
g_docker_image_ready=0
# 信号量文件描述符
g_docker_semaphore_fd=""
# 工作目录（存放各容器日志）
g_docker_workdir=""
# 宿主机预热 repodata 缓存目录（为空表示不使用缓存）
g_docker_cache_dir=""

# 最近一次 ts_aggregate_results 的汇总统计与失败包清单
g_docker_last_total=0
g_docker_last_pass=0
g_docker_last_fail=0
g_docker_last_skip=0
g_docker_last_stamp=""
g_docker_last_tsv=""
g_docker_last_summary=""
g_docker_failed_pkgs=""

# ============================================================
# 版本→镜像映射
# ============================================================

# 根据宿主机 /etc/os-release 返回对应的 Docker 基础镜像
# 注意：所有日志输出到 stderr，保证 stdout 仅返回镜像名
# 返回: "opencloudos/opencloudos9-minimal" 等
ts_docker_get_base_image() {
    # 优先使用用户手动指定的镜像
    if [ -n "$DOCKER_BASE_IMAGE" ]; then
        echo "$DOCKER_BASE_IMAGE"
        return 0
    fi

    local os_name="" os_version=""
    if [ -r /etc/os-release ]; then
        os_name=$(awk -F= '/^NAME=/{gsub(/"/, ""); print $2}' /etc/os-release)
        os_version=$(awk -F= '/^VERSION_ID=/{gsub(/"/, ""); print $2}' /etc/os-release)
    fi

    msg "宿主机 OS: ${os_name:-unknown} ${os_version:-unknown}" >&2

    # 按发行版匹配镜像
    case "$os_name" in
        "OpenCloudOS")
            case "$os_version" in
                8.*) echo "opencloudos/opencloudos:8" ;;
                9.*) echo "opencloudos/opencloudos9-minimal" ;;
                *)   echo "opencloudos/opencloudos9-minimal" ;;
            esac
            ;;
        "OpenCloudOS Stream")
            case "$os_version" in
                23)   echo "opencloudos/opencloudos:23" ;;
                23.*) echo "opencloudos/opencloudos:23.1" ;;
                8.*)  echo "opencloudos/opencloudos:8" ;;
                9.*)  echo "opencloudos/opencloudos9-minimal" ;;
                *)    echo "opencloudos/opencloudos9-minimal" ;;
            esac
            ;;
        "TencentOS Server"|"TencentOS")
            case "$os_version" in
                4.*) echo "tencentos/tencentos:4" ;;
                3.*) echo "tencentos/tencentos:3" ;;
                2.*) echo "tencentos/tencentos:2" ;;
                *)   echo "tencentos/tencentos:3" ;;
            esac
            ;;
        *)
            # 非 OpenCloudOS/TencentOS 宿主机（如开发用的 Ubuntu）
            # 默认使用 OpenCloudOS 9，用户可设 DOCKER_BASE_IMAGE 覆盖
            msg "非目标 OS 宿主机($os_name)，默认使用 opencloudos/opencloudos9-minimal" >&2
            msg "可通过 DOCKER_BASE_IMAGE 环境变量指定镜像" >&2
            echo "opencloudos/opencloudos9-minimal"
            ;;
    esac
}

# ============================================================
# 镜像与缓存管理
# ============================================================

# 构建带测试工具的基础镜像（幂等：同进程已构建则跳过）
# 参数:
#   $1 -- 基础镜像（如 opencloudos/opencloudos9-minimal）
ts_docker_build_base_image() {
    local base_image="$1"
    [ -z "$base_image" ] && { err "ts_docker_build_base_image: 基础镜像名为空"; return 1; }

    # 已构建过则跳过
    if [ "$g_docker_image_ready" -eq 1 ]; then
        msg "基础镜像 $g_docker_image_tag 已就绪，跳过构建"
        return 0
    fi

    # 拉取基础镜像（如果本地没有）
    if ! docker image inspect "$base_image" >/dev/null 2>&1; then
        msg "拉取基础镜像: $base_image"
        docker pull "$base_image" || { err "拉取镜像失败: $base_image"; return 1; }
    fi

    # 替换模板中的 {{BASE_IMAGE}} 并构建
    local template="${TST_TS_TOPDIR}/tst_lib/Dockerfile.template"
    local build_log
    build_log="$(mktemp)"
    msg "构建测试镜像 $g_docker_image_tag (基于 $base_image)..."
    if ! sed "s|{{BASE_IMAGE}}|$base_image|" "$template" | docker build -t "$g_docker_image_tag" - >"$build_log" 2>&1; then
        err "构建测试镜像失败！构建日志尾部如下:"
        tail -n 30 "$build_log" >&2
        rm -f "$build_log"
        return 1
    fi
    rm -f "$build_log"

    g_docker_image_ready=1
    msg "镜像 $g_docker_image_tag 构建完成"
}

# 预热宿主机 yum/dnf repodata 缓存（单次容器拉取元数据，供所有并发容器只读复制）
# 为什么这么做：
#   Dockerfile 为控制体积执行了 yum clean all，若不缓存，每个容器都需从远端重复下载
#   BaseOS/AppStream/EPOL 元数据（实测 ~40 MB/容器），并发时严重竞争镜像站带宽。
#   将缓存目录只读挂载并在容器启动时 cp -a 到各自私有 /var/cache/dnf，既避免多容器并发
#   写锁冲突，又将元数据下载开销从 N 次降为 1 次。
# 参数:
#   $1 -- 缓存根目录（可选，默认 ~/.cache/yum-ci-pkg-test/<image>）
#   $2 -- 是否强制刷新（1=强制刷新，0=TTL 内复用，默认 0）
#   $3 -- 缓存有效期秒数（默认 21600 = 6 小时）
ts_docker_prepare_cache() {
    local safe_tag safe_mirro
    safe_tag=$(printf '%s' "$g_docker_image_tag" | sed 's/[^a-zA-Z0-9_.-]/_/g')
    safe_mirror=$(printf '%s' "${DOCKER_YUM_MIRROR:-default}" | cksum | awk '{print $1}')
    local cache_root="${1:-${XDG_CACHE_HOME:-$HOME/.cache}/yum-ci-pkg-test/${safe_tag}_${safe_mirror}}"
    local refresh="${2:-0}"
    local ttl="${3:-21600}"

    local dnf_data_dir="$cache_root/dnf"
    local stamp_file="$cache_root/.cache_ready_ts"
    local now
    now=$(date +%s)

    if [ "$refresh" -ne 1 ] && [ -f "$stamp_file" ] && [ -d "$dnf_data_dir" ]; then
        local last_ts age
        last_ts=$(cat "$stamp_file" 2>/dev/null || echo 0)
        case "$last_ts" in ''|*[!0-9]*) last_ts=0 ;; esac
        age=$((now - last_ts))
        if [ "$age" -lt "$ttl" ] && [ -n "$(ls -A "$dnf_data_dir" 2>/dev/null)" ]; then
            g_docker_cache_dir="$dnf_data_dir"
            msg "复用宿主机 yum repodata 缓存 (年龄 ${age}s < TTL ${ttl}s): $dnf_data_dir"
            return 0
        fi
    fi

    mkdir -p "$dnf_data_dir"
    msg "预热 yum repodata 缓存到 $dnf_data_dir ..."
    local prep_log prep_cmd host_uid host_gid
    prep_log="$(mktemp)"
    host_uid=$(id -u)
    host_gid=$(id -g)
    prep_cmd="yum makecache -y && chown -R ${host_uid}:${host_gid} /var/cache/dnf"
    if [ -n "${DOCKER_YUM_MIRROR:-}" ]; then
        prep_cmd="sed -i 's|https\?://mirrors\.opencloudos\.tech/opencloudos|${DOCKER_YUM_MIRROR%/}|g' /etc/yum.repos.d/*.repo 2>/dev/null || true; ${prep_cmd}"
    fi
    if timeout 240 docker run --rm \
        --label "yum-ci.run=${g_run_id:-none}" \
        -v "$dnf_data_dir:/var/cache/dnf" \
        "$g_docker_image_tag" \
        bash -c "$prep_cmd" >"$prep_log" 2>&1; then
        date +%s > "$stamp_file"
        g_docker_cache_dir="$dnf_data_dir"
        msg "yum repodata 缓存预热完成"
    else
        msg "警告: yum repodata 缓存预热失败，将退回容器内独立拉取元数据"
        tail -n 10 "$prep_log" >&2
        g_docker_cache_dir=""
    fi
    rm -f "$prep_log"
    return 0
}

# ============================================================
# 容器执行
# ============================================================

# 生成合法且多轮次隔离的 Docker 容器名（仅允许 [a-zA-Z0-9_.-]）
# 参数:
#   $1 -- 软件包名（如 gcc-c++ / curl-7.61.1.x86_64）
_ts_docker_make_container_name() {
    local pkg_name="$1"
    local safe_pkg safe_run
    # 替换所有非法字符（如 + : ~ 等）为 _，并确保长度受控
    safe_pkg=$(printf '%s' "$pkg_name" | sed 's/[^a-zA-Z0-9_.-]/_/g' | cut -c1-64)
    [ -z "$safe_pkg" ] && safe_pkg="pkg"
    if [ -n "$g_run_id" ]; then
        safe_run=$(printf '%s' "$g_run_id" | sed 's/[^a-zA-Z0-9_.-]/_/g')
        echo "ocs_test_${safe_pkg}_${safe_run}"
    else
        echo "ocs_test_${safe_pkg}_$$"
    fi
}

# 为一个包启动测试容器，阻塞等待完成后返回
# 参数:
#   $1 -- 软件包全名（如 curl-7.61.1.x86_64）
#   $2 -- 日志目录（容器的 install/command/service/remove 日志写到这里）
#   $3 -- 桌面白名单文件（绝对路径）
#   $4 -- 服务白名单文件（绝对路径）
#   $5 -- 超时秒数（默认 600）
#   $6 -- CPU 限制（默认 1）
#   $7 -- 内存限制（默认 512m）
# 返回: 0=PASS, 1=有测试失败, 2=容器超时/异常
ts_docker_run_one() {
    local pkg_name="$1"
    local log_dir="$2"
    local desktop_white="$3"
    local service_white="$4"
    local timeout=${5:-600}
    local cpu_limit=${6:-1}
    local memory_limit=${7:-512m}

    # 卫语句：包名为空直接报错，避免起空容器
    [ -z "$pkg_name" ] && { err "ts_docker_run_one: 包名为空"; return 2; }

    mkdir -p "$log_dir"

    # runner 脚本：项目内的独立测试脚本，挂载进容器执行
    local runner_script="${TST_TS_TOPDIR}/tst_lib/runner_in_container.sh"
    # 共享判定策略库（偏差A），容器内 runner source 它
    local cmd_check_script="${TST_TS_TOPDIR}/tst_lib/ts_cmd_check.sh"

    # 白名单文件复制到日志目录并去掉 CRLF，方便容器只读挂载
    if [ -f "$desktop_white" ]; then
        tr -d '\r' < "$desktop_white" > "$log_dir/desktop_white.list" 2>/dev/null || touch "$log_dir/desktop_white.list"
    else
        touch "$log_dir/desktop_white.list"
    fi
    if [ -f "$service_white" ]; then
        tr -d '\r' < "$service_white" > "$log_dir/service_white.list" 2>/dev/null || touch "$log_dir/service_white.list"
    else
        touch "$log_dir/service_white.list"
    fi

    local container_name
    container_name=$(_ts_docker_make_container_name "$pkg_name")
    local exit_code

    # 使用数组保存挂载和环境变量参数，安全支持含空格路径
    # 容器内挂载到 /pkgtest 而非 /tmp：服务测试模式下 systemd(PID1) 会挂 tmpfs 到 /tmp
    # 遮蔽 bind mount，导致 runner.sh/result.txt 不可见(实测 exit 127)。
    local -a mount_args=(
        -v "$log_dir:/pkgtest/logs"
        -v "$runner_script:/pkgtest/runner.sh:ro"
        -v "$cmd_check_script:/pkgtest/ts_cmd_check.sh:ro"
        -v "$log_dir/desktop_white.list:/pkgtest/desktop_white.list:ro"
        -v "$log_dir/service_white.list:/pkgtest/service_white.list:ro"
    )
    if [ -n "$g_docker_cache_dir" ] && [ -d "$g_docker_cache_dir" ]; then
        mount_args+=(-v "$g_docker_cache_dir:/pkgtest/dnf_cache:ro")
    fi

    local -a env_args=(
        -e "PKG_NAME=$pkg_name"
        -e "DESKTOP_WHITE=/pkgtest/desktop_white.list"
        -e "SERVICE_WHITE=/pkgtest/service_white.list"
        -e "DO_SERVICE_TEST=${DO_SERVICE_TEST:-no}"
        -e "DOCKER_YUM_MIRROR=${DOCKER_YUM_MIRROR:-}"
    )

    if [ "${DO_SERVICE_TEST:-no}" = "yes" ]; then
        # ---- 服务测试模式（缺陷1修复）：特权容器以 systemd 为 PID 1，docker exec 跑 runner ----
        msg "[容器] 启动(服务测试模式, privileged+systemd): $pkg_name"
        _ts_docker_run_service_mode "$container_name" "$g_docker_image_tag" \
            "$timeout" "$cpu_limit" "$memory_limit" "$log_dir" \
            "${mount_args[@]}" -- "${env_args[@]}"
        exit_code=$?
    else
        # ---- 默认模式：普通容器直接跑 runner（不启动 init，启动快、开销小）----
        # --rm: 容器退出后自动删除；timeout 包裹防止单包挂死拖垮整轮
        msg "[容器] 启动: $pkg_name"
        timeout "$timeout" docker run --rm \
            --name "$container_name" \
            --label "yum-ci.run=${g_run_id:-none}" \
            --cpus "$cpu_limit" \
            --memory "$memory_limit" \
            --stop-timeout 10 \
            "${mount_args[@]}" "${env_args[@]}" \
            "$g_docker_image_tag" \
            bash /pkgtest/runner.sh > "$log_dir/runner.log" 2>&1
        exit_code=$?
    fi

    # 判断容器退出码
    if [ $exit_code -eq 0 ]; then
        msg "[容器] $pkg_name 正常退出"
        return 0
    elif [ $exit_code -eq 124 ]; then
        msg "[容器] $pkg_name 超时（${timeout}s）"
        return 2
    else
        msg "[容器] $pkg_name 异常退出 (exit=$exit_code)"
        return 1
    fi
}

# 服务测试模式：以特权容器运行 systemd(PID 1)，docker exec 执行 runne
# 选用 --entrypoint /sbin/init detached + docker exec 方案的原因：
#   systemd 必须作为 PID 1 才能引导，后台 `&` 方式(非 PID1) 实测无法启动
#   ("Couldn't find an alternative telinit implementation to spawn")。
# 参数: container_name image timeout_s cpu_limit memory_limit log_dir [mount_args...] -- [env_args...]
# 返回: 0=正常退出, 1=runner 测试失败, 2=超时或容器启动失败
_ts_docker_run_service_mode() {
    local container_name="$1" image="$2" timeout_s="$3" cpu_limit="$4" memory_limit="$5" log_dir="$6"
    shift 6

    local -a mount_args=() env_args=()
    local in_env=0 arg
    for arg in "$@"; do
        if [ "$in_env" -eq 0 ] && [ "$arg" = "--" ]; then
            in_env=1
            continue
        fi
        if [ "$in_env" -eq 0 ]; then
            mount_args+=("$arg")
        else
            env_args+=("$arg")
        fi
    done

    local _start=$SECONDS
    local _st="unknown"

    # 清理同名残留容器后，detached 启动 systemd 作 PID 1
    docker rm -f "$container_name" >/dev/null 2>&1
    if ! docker run -d --privileged --cgroupns=host \
            --cpus "$cpu_limit" --memory "$memory_limit" --stop-timeout 10 \
            --label "yum-ci.run=${g_run_id:-none}" \
            -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
            "${mount_args[@]}" \
            --name "$container_name" --entrypoint /sbin/init \
            "$image" >"$log_dir/runner.log" 2>&1; then
        err "[容器] $container_name 启动失败(privileged)"
        return 2
    fi

    # 等待 systemd 就绪：is-system-running 进入 running/degraded 即可启停服务。
    # 最多等总超时的一半，给 runner 留至少一半时间，避免等待自身吃掉全部超时。
    local _wait_cap=$(( timeout_s / 2 ))
    [ "$_wait_cap" -lt 1 ] && _wait_cap=1
    while [ $(( SECONDS - _start )) -lt "$_wait_cap" ]; do
        _st=$(docker exec "$container_name" systemctl is-system-running 2>/dev/null)
        case "$_st" in
            running|degraded) break ;;
            initializing|starting|"") sleep 1 ;;
            offline)
                # PID 1 刚拉起的最初几秒 dbus 尚未就绪可能返回 offline，短暂重试
                if [ $(( SECONDS - _start )) -lt 3 ]; then
                    sleep 1
                else
                    break
                fi
                ;;
            *) break ;;  # maintenance/stopping/unknown 等，不再空等
        esac
    done
    msg "[容器] $container_name systemd 状态: $_st"

    # 剩余时间交给 runner（docker exec），受整体超时约束
    local _remaining=$(( timeout_s - (SECONDS - _start) ))
    [ "$_remaining" -lt 5 ] && _remaining=5
    timeout "$_remaining" docker exec "${env_args[@]}" "$container_name" bash /pkgtest/runner.sh \
        >> "$log_dir/runner.log" 2>&1
    local _rc=$?

    # 清理容器（无论成功失败，配合 --rm 理念不留残留）
    docker rm -f "$container_name" >/dev/null 2>&1

    [ "$_rc" -eq 124 ] && return 2
    return "$_rc"
}

# ============================================================
# 并发控制（命名管道信号量）
# ============================================================

# 初始化信号量
# $1 -- 最大并发数（-j N）
ts_docker_init_semaphore() {
    local max_jobs="${1:-1}"
    case "$max_jobs" in ''|*[!0-9]*) max_jobs=1 ;; esac
    [ "$max_jobs" -lt 1 ] && max_jobs=1

    g_docker_workdir="$(mktemp -d)"
    local fifo_path="$g_docker_workdir/semaphore.fifo"

    mkfifo "$fifo_path"
    # 打开读写，防止管道阻塞
    exec {g_docker_semaphore_fd}<>"$fifo_path"

    # 放入 N 个令牌
    local i
    for ((i = 0; i < max_jobs; i++)); do
        echo >&${g_docker_semaphore_fd}
    done

    msg "并发信号量就绪: 最大 $max_jobs 个容器同时运行"
}

# 获取一个执行槽位（无可用槽位时阻塞等待）
ts_docker_acquire_slot() {
    read -r -u ${g_docker_semaphore_fd}
}

# 释放一个执行槽位
ts_docker_release_slot() {
    echo >&${g_docker_semaphore_fd}
}

# 销毁信号量（幂等：允许重复调用或在初始化前调用）
ts_docker_destroy_semaphore() {
    if [ -n "$g_docker_semaphore_fd" ]; then
        exec {g_docker_semaphore_fd}>&- 2>/dev/null || true
        g_docker_semaphore_fd=""
    fi
    if [ -n "$g_docker_workdir" ] && [ -d "$g_docker_workdir" ]; then
        rm -rf "$g_docker_workdir" 2>/dev/null || true
    fi
    g_docker_workdir=""
}

# ============================================================
# 结果汇总
# ============================================================

# 打印一个分类块：标题 + 明细或(无)（辅助函数）
# 参数: 标题 / 数量 / 明细(含\n分隔的多行)
_ts_docker_print_category() {
    local title="$1"
    local count="$2"
    local detail="$3"
    echo "【${title}】($count)"
    if [ "$count" -gt 0 ]; then
        # %b 让明细里的 \n 转义为换行
        printf '%b' "$detail"
    else
        echo "(无)"
    fi
    echo ""
}

# 汇总各容器结果，生成 TSV 总报告 + 分类失败汇总 + 对账校验
# 参数:
#   $1 -- 包列表文件（绝对路径）
#   $2 -- 日志根目录（各包 result.txt 在其下 <pkg>/result.txt）
#   $3 -- 输出目录
#   $4 -- 并发度（写入汇总头）
# 输出文件:
#   package-command-result-<时间>.txt   TSV 逐包结果（含 service 列）
#   failure-summary-<时间>.txt          分类失败汇总 + 对账
ts_aggregate_results() {
    local pkg_list="$1"
    local log_root="$2"
    local output_dir="$3"
    local jobs="$4"

    mkdir -p "$output_dir"
    local stamp
    stamp=$(date +%Y%m%d-%H%M%S)
    local tsv_file="$output_dir/package-command-result-${stamp}.txt"
    local summary_file="$output_dir/failure-summary-${stamp}.txt"

    local total=0 pass=0 fail=0 skip=0
    local failed_pkgs=""
    # 各类失败/跳过的明细，每条以 \n 结尾，最后用 printf %b 输出
    local install_fails="" remove_fails="" command_fails="" service_fails="" skip_items=""
    local install_fail_n=0 remove_fail_n=0 command_fail_n=0 service_fail_n=0

    printf "# source-package\tbinary_package\tinstall\tcommand\tservice\tremove\n" > "$tsv_file"

    while read -r pkg _; do
        # 去掉 CRLF 行尾
        pkg="${pkg%$'\r'}"
        [ -z "$pkg" ] && continue
        case "$pkg" in \#*) continue ;; esac
        total=$((total + 1))

        local rfile="$log_root/$pkg/result.txt"
        local src bin install command service remove
        local install_reason="" command_reason="" service_reason="" remove_reason=""
        local cmd_skip_reason="" svc_skip_reason=""

        if [ -f "$rfile" ]; then
            src=$(grep "^SRC_PKG:" "$rfile" | head -1 | cut -d: -f2- | tr -d '\r')
            bin=$(grep "^BIN_PKG:" "$rfile" | head -1 | cut -d: -f2- | tr -d '\r')
            install=$(grep "^INSTALL:" "$rfile" | head -1 | cut -d: -f2 | tr -d '\r')
            command=$(grep "^COMMAND:" "$rfile" | head -1 | cut -d: -f2 | tr -d '\r')
            service=$(grep "^SERVICE:" "$rfile" | head -1 | cut -d: -f2 | tr -d '\r')
            remove=$(grep "^REMOVE:" "$rfile" | head -1 | cut -d: -f2 | tr -d '\r')
            # 失败原因：KEY:FAIL:reason 的第三段起
            install_reason=$(grep "^INSTALL:FAIL:" "$rfile" | head -1 | cut -d: -f3- | tr -d '\r')
            command_reason=$(grep "^COMMAND:FAIL:" "$rfile" | head -1 | cut -d: -f3- | tr -d '\r')
            service_reason=$(grep "^SERVICE:FAIL:" "$rfile" | head -1 | cut -d: -f3- | tr -d '\r')
            remove_reason=$(grep "^REMOVE:FAIL:" "$rfile" | head -1 | cut -d: -f3- | tr -d '\r')
            # 跳过原因：KEY:SKIP:reason
            cmd_skip_reason=$(grep "^COMMAND:SKIP:" "$rfile" | head -1 | cut -d: -f3- | tr -d '\r')
            svc_skip_reason=$(grep "^SERVICE:SKIP:" "$rfile" | head -1 | cut -d: -f3- | tr -d '\r')
        else
            # 容器异常没产出 result.txt
            src="unknown"; bin="$pkg"
            install="UNKNOWN"; command="UNKNOWN"; service="UNKNOWN"; remove="UNKNOWN"
        fi

        [ -z "$src" ] && src="unknown"
        [ -z "$bin" ] && bin="$pkg"
        [ -z "$install" ] && install="UNKNOWN"
        [ -z "$command" ] && command="UNKNOWN"
        [ -z "$service" ] && service="UNKNOWN"
        [ -z "$remove" ] && remove="UNKNOWN"

        # 写 TSV 行
        printf "%s\t%s\t%s\t%s\t%s\t%s\n" \
            "$src" "$bin" "$install" "$command" "$service" "$remove" >> "$tsv_file"

        # 分类：每个包归入"首个失败/缺失步骤"对应类别（按执行顺序 install>command>service>remove），
        # 保证各类失败计数之和 = 失败总数（与验收示例 3+2+7+0=12 一致），避免一个包被多类重复计数。
        #   FAIL    = 该步骤真实失败
        #   UNKNOWN = 容器超时/异常退出导致该步骤未产出结果（原实现误判为通过，此处纠正）
        local is_fail=0
        local _reason
        if [ "$install" = "FAIL" ] || [ "$install" = "UNKNOWN" ]; then
            if [ "$install" = "UNKNOWN" ]; then _reason="容器超时或异常退出（未产出 install 结果）"; else _reason="$install_reason"; fi
            install_fails="${install_fails}${bin} 原因: ${_reason}\n"
            install_fail_n=$((install_fail_n + 1)); is_fail=1
        elif [ "$command" = "FAIL" ] || [ "$command" = "UNKNOWN" ]; then
            if [ "$command" = "UNKNOWN" ]; then
                command_fails="${command_fails}${bin} 原因: 容器超时或异常退出（未产出 command 结果）\n"
            else
                # 偏差B: 解析 COMMAND:FAIL 的 "cmd|reason;;cmd|reason"，按命令逐条输出失败明细。
                # 用 < <(...) 而非管道，确保 while 体在当前 shell 内、command_fails 修改生效。
                local _detail _entry _fc _f
                _detail=$(printf '%s' "$command_reason" | sed 's/.*失败: //')
                if [ -n "$_detail" ] && printf '%s' "$_detail" | grep -q '|'; then
                    # || [ -n "$_entry" ] 处理末行无换行(经 tr 转换后最后一项常缺尾换行)
                    while IFS= read -r _entry || [ -n "$_entry" ]; do
                        [ -z "$_entry" ] && continue
                        _fc="${_entry%%|*}"   # 失败命令
                        _fr="${_entry#*|}"    # 失败原因
                        command_fails="${command_fails}${bin} 命令: ${_fc} 原因: ${_fr}\n"
                    done < <(printf '%s' "$_detail" | tr ';' '\n')
                else
                    # 老格式或无法解析，退化为单行
                    command_fails="${command_fails}${bin} 原因: ${command_reason}\n"
                fi
            fi
            command_fail_n=$((command_fail_n + 1)); is_fail=1
        elif [ "$service" = "FAIL" ] || [ "$service" = "UNKNOWN" ]; then
            if [ "$service" = "UNKNOWN" ]; then _reason="容器超时或异常退出（未产出 service 结果）"; else _reason="$service_reason"; fi
            service_fails="${service_fails}${bin} 原因: ${_reason}\n"
            service_fail_n=$((service_fail_n + 1)); is_fail=1
        elif [ "$remove" = "FAIL" ] || [ "$remove" = "UNKNOWN" ]; then
            if [ "$remove" = "UNKNOWN" ]; then _reason="容器超时或异常退出（未产出 remove 结果）"; else _reason="$remove_reason"; fi
            remove_fails="${remove_fails}${bin} 原因: ${_reason}\n"
            remove_fail_n=$((remove_fail_n + 1)); is_fail=1
        fi

        # 整体归类：有 FAIL 算失败；桌面白名单/服务白名单跳过算跳过；否则通过
        if [ $is_fail -eq 1 ]; then
            fail=$((fail + 1))
            failed_pkgs="${failed_pkgs}${pkg}"$'\n'
        elif echo "$cmd_skip_reason" | grep -q "桌面白名单"; then
            skip=$((skip + 1))
            skip_items="${skip_items}${bin} (桌面白名单, 跳过命令测试)\n"
        elif echo "$svc_skip_reason" | grep -q "需特殊配置"; then
            skip=$((skip + 1))
            skip_items="${skip_items}${bin} (含服务包, 需特殊配置, 跳过服务启动)\n"
        else
            pass=$((pass + 1))
        fi
    done < "$pkg_list"

    # 生成分类失败汇总
    {
        echo "========== 测试失败汇总 ($(date '+%Y-%m-%d %H:%M:%S')) =========="
        echo "环境: docker | 并发度: $jobs | 待测包总数: $total | 通过: $pass | 失败: $fail | 跳过: $skip"
        echo ""
        _ts_docker_print_category "安装失败" "$install_fail_n" "$install_fails"
        _ts_docker_print_category "卸载失败" "$remove_fail_n" "$remove_fails"
        _ts_docker_print_category "命令测试失败" "$command_fail_n" "$command_fails"
        _ts_docker_print_category "服务测试失败" "$service_fail_n" "$service_fails"
        _ts_docker_print_category "跳过项" "$skip" "$skip_items"
        echo "通过($pass) + 失败($fail) + 跳过($skip) = 待测总数($total)"
        if [ $((pass + fail + skip)) -eq $total ]; then
            echo "对账: 通过"
        else
            echo "对账: 不平 (差 $((total - pass - fail - skip)))"
        fi
        echo "======================================================="
    } > "$summary_file"

    g_docker_last_total=$total
    g_docker_last_pass=$pass
    g_docker_last_fail=$fail
    g_docker_last_skip=$skip
    g_docker_last_stamp="$stamp"
    g_docker_last_tsv="$tsv_file"
    g_docker_last_summary="$summary_file"
    g_docker_failed_pkgs="$failed_pkgs"

    msg "TSV 报告: $tsv_file"
    msg "失败汇总: $summary_file"
    msg "通过: $pass | 失败: $fail | 跳过: $skip | 总数: $total"
}
