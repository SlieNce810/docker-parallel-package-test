#!/bin/bash
###############################################################################
# @用例ID: 20260726-000001-000000001
# @用例名称: command-execute-docker
# @用例级别: 3
# @用例标签:
# @用例类型: 功能测试
# @自动化: 1
# @用例描述: Docker并发方式测试软件包安装/命令执行/服务启停，替代QEMU串行方案
###############################################################################
# 在 source common.sh (会 cd 到 testcase 目录) 前保存调用方原始工作目录
[ -z "$TST_TS_ORI_CWD" ] && export TST_TS_ORI_CWD="$(pwd)"
[ -z "$TST_TS_TOPDIR" ] && {
    TST_TS_TOPDIR="$(realpath "$(dirname "$0")/..")"
    export TST_TS_TOPDIR
}
source "${TST_TS_TOPDIR}/tst_common/lib/common.sh" || exit 1
source "${TST_TS_TOPDIR}/tst_lib/ts_docker.sh" || exit 1
###############################################################################

g_tmpdir="$(mktemp -d)"
g_docker_container_prefix="ocs_test"
g_run_id=""
export g_run_id

_usage() {
    cat << 'EOF'
用法:
  ./testcase/command-execute-docker.sh [选项] <pkg_list> [desktop_white] [service_white]
  ./tsuite run command-execute-docker.sh [选项] <pkg_list> [desktop_white] [service_white]

位置参数:
  pkg_list             待测软件包列表文件（必填）
  desktop_white        桌面白名单文件（可选，默认 testcase/desktop-white.pkg）
  service_white        服务白名单文件（可选，默认 testcase/service-white.pkg）

可选选项:
  -j, --jobs N         并发容器数（默认: 4）
  --timeout SEC        单容器超时秒数（默认: 600）
  --cpu-limit N        每容器 CPU 核数限制（默认: 1）
  --memory-limit M     每容器内存限制（默认: 512m）
  --service-test       启用容器内 systemd 服务启停测试（--privileged + /sbin/init）
  --keep-logs          保留全部容器日志到 output-dir（默认仅保留失败包日志）
  --output-dir DIR     报告输出目录（默认: 调用时当前目录）
  --cache-dir DIR      指定宿主机 yum repodata 缓存目录
  --refresh-cache      强制刷新宿主机 yum repodata 缓存
  --no-cache           禁用宿主机 repodata 缓存，容器内独立拉取元数据
  --mirror URL|tencent 覆盖容器内 OpenCloudOS yum 镜像源（tencent=mirrors.tencent.com）
  --allow-pkg-fail     即使存在包失败，测试用例仍返回 0（仅生成报告）
  -h, --help           显示此帮助信息
EOF
}

# 将用户传入的相对路径解析为绝对路径（优先相对于调用目录，再回退到仓库根目录）
_resolve_input_path() {
    local p="$1"
    [ -z "$p" ] && return 0
    case "$p" in
        /*) realpath -m "$p" ;;
        *)
            if [ -n "$TST_TS_ORI_CWD" ] && [ -e "$TST_TS_ORI_CWD/$p" ]; then
                realpath "$TST_TS_ORI_CWD/$p"
            elif [ -e "$TST_TS_TOPDIR/$p" ]; then
                realpath "$TST_TS_TOPDIR/$p"
            else
                realpath -m "${TST_TS_ORI_CWD:-$PWD}/$p"
            fi
            ;;
    esac
}

_resolve_output_dir() {
    local d="$1"
    case "$d" in
        /*) realpath -m "$d" ;;
        *)  realpath -m "${TST_TS_ORI_CWD:-$TST_TS_TOPDIR}/$d" ;;
    esac
}

_require_opt_arg() {
    local opt="$1" count="$2"
    if [ "$count" -lt 2 ]; then
        err "选项 $opt 缺少参数"
        return 1
    fi
}

_is_pos_int() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) [ "$1" -ge 1 ] ;;
    esac
}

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

    if [ "$total" -eq 0 ]; then
        msg "过滤后无待测包，跳过容器执行"
        return 0
    fi

    # 初始化信号量（fifo 令牌池）
    ts_docker_init_semaphore "$jobs"

    # 逐包派发：主循环在 acquire 阻塞，控制 fork 节奏，避免一次起太多子进程
    local index=0
    while read -r pkg _; do
        pkg="${pkg%$'\r'}"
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
    if [ -n "$g_run_id" ]; then
        docker ps -a --filter "label=yum-ci.run=$g_run_id" --format "{{.Names}}" 2>/dev/null | while read -r name; do
            [ -n "$name" ] && docker rm -f "$name" >/dev/null 2>&1
        done
    else
        docker ps -a --filter "name=^${g_docker_container_prefix}_" --format "{{.Names}}" 2>/dev/null | while read -r name; do
            [ -n "$name" ] && docker rm -f "$name" >/dev/null 2>&1
        done
    fi
    ts_docker_destroy_semaphore 2>/dev/null
}

# 过滤待测包清单（剥离 CR、去重、排除 debuginfo/debugsource/i[3-6]86/livepatch-kernel-）
filter_package_list() {
    local src_list="$1"
    local dst_list="$2"
    awk '
        { gsub(/\r/, "") }
        NF && $1 !~ /^#/ &&
        $1 !~ /livepatch-kernel-/ &&
        $1 !~ /-debuginfo(-|\.|$)/ &&
        $1 !~ /-debugsource(-|\.|$)/ &&
        $1 !~ /[.]i[3-6]86$/ && !seen[$1]++ { print $1 }
    ' "$src_list" > "$dst_list"
}

do_test() {
    msg "this is do_test $*"

    # ---- 默认参数 ----
    local jobs=4
    local timeout=600
    local cpu_limit=1
    local memory_limit=512m
    local do_service_test=0
    local keep_logs=0
    local use_cache=1
    local refresh_cache=0
    local cache_dir=""
    local yum_mirror="${DOCKER_YUM_MIRROR:-}"
    local allow_pkg_fail=0
    local output_dir="."

    # ---- 解析可选参数 ----
    local pos_args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                _usage
                return 0
                ;;
            -j|--jobs)
                _require_opt_arg "$1" "$#" || return 1
                jobs="$2"; shift 2 ;;
            -j[0-9]*)
                jobs="${1#-j}"; shift ;;
            --jobs=*)
                jobs="${1#--jobs=}"; shift ;;
            --timeout)
                _require_opt_arg "$1" "$#" || return 1
                timeout="$2"; shift 2 ;;
            --timeout=*)
                timeout="${1#--timeout=}"; shift ;;
            --cpu-limit)
                _require_opt_arg "$1" "$#" || return 1
                cpu_limit="$2"; shift 2 ;;
            --cpu-limit=*)
                cpu_limit="${1#--cpu-limit=}"; shift ;;
            --memory-limit)
                _require_opt_arg "$1" "$#" || return 1
                memory_limit="$2"; shift 2 ;;
            --memory-limit=*)
                memory_limit="${1#--memory-limit=}"; shift ;;
            --service-test)
                do_service_test=1; shift ;;
            --keep-logs)
                keep_logs=1; shift ;;
            --output-dir)
                _require_opt_arg "$1" "$#" || return 1
                output_dir="$2"; shift 2 ;;
            --output-dir=*)
                output_dir="${1#--output-dir=}"; shift ;;
            --cache-dir)
                _require_opt_arg "$1" "$#" || return 1
                cache_dir="$2"; shift 2 ;;
            --cache-dir=*)
                cache_dir="${1#--cache-dir=}"; shift ;;
            --refresh-cache)
                refresh_cache=1; shift ;;
            --no-cache)
                use_cache=0; shift ;;
            --mirror)
                _require_opt_arg "$1" "$#" || return 1
                yum_mirror="$2"; shift 2 ;;
            --mirror=*)
                yum_mirror="${1#--mirror=}"; shift ;;
            --allow-pkg-fail)
                allow_pkg_fail=1; shift ;;
            --)
                shift
                while [ $# -gt 0 ]; do pos_args+=("$1"); shift; done
                ;;
            -*)
                err "未知选项: $1"
                _usage >&2
                return 1
                ;;
            *)
                pos_args+=("$1"); shift ;;
        esac
    done

    _is_pos_int "$jobs" || { err "无效并发数 -j: $jobs (必须为正整数)"; return 1; }
    _is_pos_int "$timeout" || { err "无效超时 --timeout: $timeout (必须为正整数)"; return 1; }

    case "$yum_mirror" in
        tencent) yum_mirror="https://mirrors.tencent.com/opencloudos" ;;
    esac
    export DOCKER_YUM_MIRROR="$yum_mirror"

    local pkg_list="${pos_args[0]}"
    local desktop_white="${pos_args[1]:-${TST_TS_TOPDIR}/testcase/desktop-white.pkg}"
    local service_white="${pos_args[2]:-${TST_TS_TOPDIR}/testcase/service-white.pkg}"

    # 卫语句：参数1必填
    [ -z "$pkg_list" ] && { err "缺少参数1: 待测软件包列表文件"; _usage >&2; return 1; }

    pkg_list="$(_resolve_input_path "$pkg_list")"
    desktop_white="$(_resolve_input_path "$desktop_white")"
    service_white="$(_resolve_input_path "$service_white")"
    output_dir="$(_resolve_output_dir "$output_dir")"

    assert_true [ -f "$pkg_list" ]
    assert_true [ -f "$desktop_white" ]
    assert_true [ -f "$service_white" ]

    # 过滤无需/不宜测试的包，生成过滤后清单供并发与汇总共用
    local filtered_list="$g_tmpdir/pkg.filtered.list"
    filter_package_list "$pkg_list" "$filtered_list"
    local raw_cnt filt_cnt
    raw_cnt=$(grep -cvE '^\s*$|^\s*#' "$pkg_list" 2>/dev/null || echo 0)
    filt_cnt=$(grep -cvE '^\s*$' "$filtered_list" 2>/dev/null || echo 0)
    msg "待测包过滤: 原始 $raw_cnt -> 保留 $filt_cnt (跳过 debuginfo/debugsource/i386/livepatch-kernel)"
    pkg_list="$filtered_list"

    # 服务测试开关传给 runner（兼容 --service-test 参数与 DO_SERVICE_TEST=yes/1 环境变量）
    if [ "$do_service_test" -eq 1 ]; then
        export DO_SERVICE_TEST="yes"
    else
        case "${DO_SERVICE_TEST:-no}" in
            1|yes|true|YES|TRUE) export DO_SERVICE_TEST="yes" ;;
            *) export DO_SERVICE_TEST="no" ;;
        esac
    fi

    # 生成本轮 run_id(时间戳+pid)，作为容器 label 供 cleanup 精确清理本轮容器
    g_run_id="$(date '+%Y%m%d-%H%M%S')-$$"
    export g_run_id

    # 注册 cleanup：提前注册，任何异常退出都能清理残留容器
    trap cleanup_containers EXIT INT TERM

    local log_root="$g_tmpdir/logs"
    mkdir -p "$log_root"

    if [ "$filt_cnt" -gt 0 ]; then
        # @测试步骤:1: 构建基础镜像（一次性，已构建则跳过）
        local base_image
        base_image=$(ts_docker_get_base_image)
        assert_true ts_docker_build_base_image "$base_image"

        # 可选预热宿主机 yum repodata 缓存（默认开启，--no-cache 关闭）
        if [ "$use_cache" -eq 1 ]; then
            ts_docker_prepare_cache "$cache_dir" "$refresh_cache"
        else
            g_docker_cache_dir=""
        fi

        # @测试步骤:2: 并发执行所有包的 安装→命令→服务→卸载
        # @预期结果:2: 各包结果写入各自日志目录的 result.txt
        run_all_packages "$pkg_list" "$desktop_white" "$service_white" \
            "$log_root" "$jobs" "$timeout" "$cpu_limit" "$memory_limit"
    fi

    # @测试步骤:3: 汇总 TSV 总报告 + 分类失败汇总 + 对账
    ts_aggregate_results "$pkg_list" "$log_root" "$output_dir" "$jobs"

    # 日志保留策略：--keep-logs 保留全部；否则仅保留失败包日志（避免全部丢失排障依据）
    if [ "$keep_logs" -eq 1 ] && [ -n "$(ls -A "$log_root" 2>/dev/null)" ]; then
        local saved_logs="$output_dir/docker-logs-${g_docker_last_stamp}"
        mkdir -p "$saved_logs"
        cp -a "$log_root/." "$saved_logs/"
        msg "已保留全部容器日志: $saved_logs"
    elif [ "${g_docker_last_fail:-0}" -gt 0 ] && [ -n "$g_docker_failed_pkgs" ]; then
        local saved_logs="$output_dir/docker-logs-${g_docker_last_stamp}"
        mkdir -p "$saved_logs"
        while IFS= read -r _fp; do
            [ -z "$_fp" ] && continue
            [ -d "$log_root/$_fp" ] && cp -a "$log_root/$_fp" "$saved_logs/"
        done <<< "$g_docker_failed_pkgs"
        msg "已保留失败包日志: $saved_logs"
    fi

    if [ "${g_docker_last_fail:-0}" -gt 0 ] && [ "$allow_pkg_fail" -eq 0 ]; then
        err "有 $g_docker_last_fail 个软件包测试失败，详见 $g_docker_last_summary"
        return 1
    fi
    return 0
}

tc_teardown() {
    msg "this is tc_teardown"
    rm -rfv "$g_tmpdir" || return 1
    return 0
}

###############################################################################
for _arg in "$@"; do
    case "$_arg" in
        --) break ;;
        -h|--help) _usage; exit 0 ;;
    esac
done
tst_main "$@"
###############################################################################
