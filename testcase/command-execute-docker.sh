#!/bin/bash
###############################################################################
# @用例ID: 20260726-000001-000000001
# @用例名称: command-execute-docke
# @用例级别: 3
# @用例标签:
# @用例类型: 功能测试
# @自动化: 1
# @用例描述: Docker并发方式测试软件包安装/命令执行/服务启停，替代QEMU串行方案
###############################################################################
[ -z "$TST_TS_TOPDIR" ] && {
    TST_TS_TOPDIR="$(realpath "$(dirname "$0")/..")"
    export TST_TS_TOPDIR
}
source "${TST_TS_TOPDIR}/tst_common/lib/common.sh" || exit 1
source "${TST_TS_TOPDIR}/tst_lib/ts_docker.sh" || exit 1
###############################################################################

g_tmpdir="$(mktemp -d)"
# 容器名前缀(可读性)与本轮 run_id(精确清理，借鉴 PR#4：按 label 只清本轮容器，
# 避免静态名字前缀把其他并发轮次的容器一并删掉)
g_docker_container_prefix="ocs_test"
g_run_id=""
export g_run_id

tc_setup() {
    msg "this is tc_setup"
    msg "g_tmpdir=$g_tmpdir"

    # @预置条件: Docker 守护进程可用
    assert_true docker info >/dev/null 2>&1
    return 0
}

# 并发执行所有待测包：每个包起一个独立容器，信号量控制并发数
# 参数: 包列表 / 桌面白名单 / 服务白名单 / 日志根目录 / 并发数 / 超时 / CPU / 内存
run_all_packages() {
    local pkg_list="$1"
    local desktop_white="$2"
    local service_white="$3"
    local log_root="$4"
    local jobs="$5"
    local timeout="$6"
    local cpu_limit="$7"
    local memory_limit="$8"

    local total
    total=$(grep -cvE '^\s*$|^\s*#' "$pkg_list" 2>/dev/null || echo 0)
    msg "待测包总数: $total, 并发度: $jobs"

    # 初始化信号量（fifo 令牌池）
    ts_docker_init_semaphore "$jobs"

    # 逐包派发：主循环在 acquire 阻塞，控制 fork 节奏，避免一次起太多子进程
    local index=0
    while read -r pkg; do
        # 去掉行尾 \r（包列表文件可能来自 Windows，带 CRLF）
        pkg="${pkg%$'\r'}"
        # 跳过空行和注释行
        [ -z "$pkg" ] && continue
        case "$pkg" in \#*) continue ;; esac

        index=$((index + 1))
        local pkg_log="$log_root/$pkg"
        mkdir -p "$pkg_log"

        # 拿令牌：无可用槽位时阻塞，等前面的容器完成释放
        ts_docker_acquire_slot

        # 子 shell 跑容器，完成后释放令牌给下一个包
        # || true 确保即使 run_one 异常也释放令牌，避免信号量死锁
        (
            ts_docker_run_one "$pkg" "$pkg_log" "$desktop_white" "$service_white" \
                "$timeout" "$cpu_limit" "$memory_limit" >/dev/null 2>&1 || true
            ts_docker_release_slot
        ) &

        msg "已派发 $index/$total: $pkg"
    done < "$pkg_list"

    # 等待所有后台容器跑完
    msg "等待所有容器完成 ..."
    wait
    ts_docker_destroy_semaphore
    msg "全部容器执行完毕"
}

# 清理所有残留的测试容器和信号量（Ctrl+C 或异常退出时调用）
cleanup_containers() {
    msg "cleanup: 清理本轮残留容器 (run_id=${g_run_id:-none}) ..."
    # 优先按本轮 run_id 的 label 精确清理(借鉴 PR#4)，避免静态前缀误删其他并发轮次容器；
    # run_id 未设置时退回名字前缀
    if [ -n "$g_run_id" ]; then
        docker ps -a --filter "label=yum-ci.run=$g_run_id" --format "{{.Names}}" 2>/dev/null | while read -r name; do
            docker rm -f "$name" >/dev/null 2>&1
        done
    else
        docker ps -a --filter "name=^${g_docker_container_prefix}_" --format "{{.Names}}" 2>/dev/null | while read -r name; do
            docker rm -f "$name" >/dev/null 2>&1
        done
    fi
    # 销毁信号量（可能已销毁，吞掉错误）
    ts_docker_destroy_semaphore 2>/dev/null
}

do_test() {
    msg "this is do_test $*"

    # ---- 默认参数 ----
    local jobs=4
    local timeout=600
    local cpu_limit=1
    local memory_limit=512m
    local do_service_test=0
    local output_dir="."

    # ---- 解析可选参数（-j / --timeout 等），剩余位置参数为 3 个文件 ----
    local pos_args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -j) jobs="$2"; shift 2 ;;
            --timeout) timeout="$2"; shift 2 ;;
            --cpu-limit) cpu_limit="$2"; shift 2 ;;
            --memory-limit) memory_limit="$2"; shift 2 ;;
            --service-test) do_service_test=1; shift ;;
            --output-dir) output_dir="$2"; shift 2 ;;
            *) pos_args+=("$1"); shift ;;
        esac
    done

    local pkg_list="${pos_args[0]}"
    local desktop_white="${pos_args[1]}"
    local service_white="${pos_args[2]}"

    # 卫语句：3 个必填参数缺一不可
    [ -z "$pkg_list" ] && { err "缺少参数1: 待测软件包列表文件"; return 1; }
    [ -z "$desktop_white" ] && { err "缺少参数2: 桌面白名单文件"; return 1; }
    [ -z "$service_white" ] && { err "缺少参数3: 服务白名单文件"; return 1; }

    # 转绝对路径（容器挂载需要绝对路径）
    pkg_list="$(realpath "$pkg_list")"
    desktop_white="$(realpath "$desktop_white")"
    service_white="$(realpath "$service_white")"

    assert_true [ -f "$pkg_list" ]
    assert_true [ -f "$desktop_white" ]
    assert_true [ -f "$service_white" ]

    # 过滤无需/不宜测试的包(借鉴 PR#4)，生成过滤后清单供并发与汇总共用，
    # 保证被过滤的包不计入对账(否则聚合会因无 result.txt 计为 FAIL)：
    #   -debuginfo-/-debugsource- 调试符号包无二进制命令；
    #   *.i386/.i486/.i586/.i686 32 位包在 64 位被测系统无需测；
    #   livepatch-kernel- 内核热补丁特殊；同时去重。
    local filtered_list="$g_tmpdir/pkg.filtered.list"
    awk '
        NF && $1 !~ /^#/ &&
        $1 !~ /livepatch-kernel-/ &&
        $1 !~ /-debuginfo-/ &&
        $1 !~ /-debugsource-/ &&
        $1 !~ /[.]i[3-6]86$/ && !seen[$1]++ { print $1 }
    ' "$pkg_list" > "$filtered_list"
    msg "待测包过滤: 原始 $(grep -cvE '^\s*$|^\s*#' "$pkg_list" 2>/dev/null || echo 0) -> 保留 $(grep -cvE '^\s*$' "$filtered_list" 2>/dev/null || echo 0) (跳过 debuginfo/debugsource/i386/livepatch-kernel)"
    pkg_list="$filtered_list"

    # 服务测试开关传给 runner（通过环境变量，容器内读取）
    export DO_SERVICE_TEST=$do_service_test

    # 生成本轮 run_id(时间戳+pid)，作为容器 label 供 cleanup 精确清理本轮容器(借鉴 PR#4)
    g_run_id="$(date '+%Y%m%d-%H%M%S')-$$"
    export g_run_id

    # 注册 cleanup：提前注册，任何异常退出都能清理残留容器
    trap cleanup_containers EXIT INT TERM

    # @测试步骤:1: 构建基础镜像（一次性，已构建则跳过）
    local base_image
    base_image=$(ts_docker_get_base_image)
    assert_true ts_docker_build_base_image "$base_image"

    # 准备日志根目录（按包名分子目录）
    local log_root="$g_tmpdir/logs"
    mkdir -p "$log_root"

    # @测试步骤:2: 并发执行所有包的 安装→命令→服务→卸载
    # @预期结果:2: 各包结果写入各自日志目录的 result.txt
    run_all_packages "$pkg_list" "$desktop_white" "$service_white" \
        "$log_root" "$jobs" "$timeout" "$cpu_limit" "$memory_limit"

    # @测试步骤:3: 汇总 TSV 总报告 + 分类失败汇总 + 对账
    ts_aggregate_results "$pkg_list" "$log_root" "$output_dir" "$jobs"
    return 0
}

tc_teardown() {
    msg "this is tc_teardown"
    rm -rfv "$g_tmpdir" || return 1
    return 0
}

###############################################################################
tst_main "$@"
###############################################################################
