#!/bin/bash
# ts_cmd_check.sh - 单条命令可执行性判定策略（共享库）
#
# 偏差A修复：消除 tst_lib/ts_common.sh::test_command_execute (QEMU 串行路径) 与
# tst_lib/runner_in_container.sh (Docker 并发路径) 之间重复且已发生漂移的判定逻辑，
# 统一为一处实现，两路径均 source 本文件并调用 ts_cmd_check_one。
#
# 设计约束（纯函数，无框架依赖）：
#   - 不 source tst_common/lib/common.sh，不依赖 msg/assert_true，可在最小容器内独立运行；
#   - 仅用标准工具: file/realpath/strace/timeout/grep/ls；
#   - 兼容两种环境：宿主机/QEMU（/proc/sys/kernel/core_pattern 可写）与 Docker 容器
#     （/proc 只读，core_pattern 写入需吞错，故用 { ...; } 2>/dev/null || true）。
#
# 对外接口：
#   ts_cmd_check_one <cmd> <workdir> <tag>
#     <cmd>     待测命令绝对路径
#     <workdir> 日志/core 文件存放目录（绝对路径）
#     <tag>     本次判定标识，用于命名 ${workdir}/${tag}.log 与 ${workdir}/${tag}.core
#   返回: 0 = 可执行(PASS)；1 = 不可执行(FAIL)
#   全局: TS_CMD_REASON 失败原因(PASS 时为 "ok")，供汇总分类输出(偏差B)
#
# 判定优先级（与原 test_command_execute 一致，统一两路径差异）：
#   1. --help 成功且无 core            -> PASS
#   2. --version 成功且无 core         -> PASS
#   3. 产生 core dump                  -> FAIL(core dumped)
#   4. 缺库                            -> FAIL(缺库)
#   5. 符号链接目标不存在(realpath 失败)-> FAIL(符号链接失效)
#   6. ELF 文件 strace exec=0          -> PASS
#   7. 裸执行成功且无 core             -> PASS
#   8. 输出含帮助关键词                -> PASS
#   9. 脚本文本文件                    -> PASS(忽略)
#   10. 其余                           -> FAIL(exec失败)

TS_CMD_REASON="ok"

# 是否已产生 core 文件（$1 = core 文件前缀，含通配匹配 *.core / *.core.PID 等）
_ts_cmd_core_exists() { ls "${1}"* >/dev/null 2>&1; }

ts_cmd_check_one() {
    local cmd="$1"
    local workdir="$2"
    local tag="$3"
    local log="$workdir/${tag}.log"
    local core_prefix="$workdir/${tag}.core"

    TS_CMD_REASON="ok"

    # 设置 core dump 路径：宿主机/QEMU 可写 /proc/sys/kernel/core_pattern。
    # 但 core_pattern 是非命名空间化的内核全局设置--特权容器写它会污染宿主机，且多容器
    # 并发会互相覆盖。故容器场景由调用方设 TST_COMMAND_SKIP_CORE_PATTERN_WRITE=1 跳过
    # (借鉴 gitee PR#4)。代价：容器内无法通过 core 文件判定崩溃，改由退出码/strace 等策略兜底。
    if [ "${TST_COMMAND_SKIP_CORE_PATTERN_WRITE:-0}" != "1" ]; then
        { echo "$core_prefix" > /proc/sys/kernel/core_pattern; } 2>/dev/null || true
    fi

    # 策略 1: --help 成功且无 core
    if timeout -s SIGKILL 1 "$cmd" --help >"$log" 2>&1; then
        if _ts_cmd_core_exists "$core_prefix"; then TS_CMD_REASON="段错误 core dumped (--help)"; return 1; fi
        return 0
    fi
    # 策略 2: --version 成功且无 core
    if timeout -s SIGKILL 1 "$cmd" --version >>"$log" 2>&1; then
        if _ts_cmd_core_exists "$core_prefix"; then TS_CMD_REASON="段错误 core dumped (--version)"; return 1; fi
        return 0
    fi
    # 策略 3: 产生了 core dump
    if _ts_cmd_core_exists "$core_prefix"; then TS_CMD_REASON="段错误 core dumped"; return 1; fi
    # 策略 4: 缺库
    if grep -q "error while loading shared libraries" "$log" 2>/dev/null; then
        local _lib
        _lib=$(grep -oE 'lib[^ :]*\.so[^ :]*' "$log" 2>/dev/null | head -1)
        TS_CMD_REASON="缺库 ${_lib:-shared libraries}"; return 1
    fi
    # 策略 5: 符号链接目标不存在（-e 要求路径上每一级及最终目标均真实存在）
    if ! realpath -e "$cmd" >/dev/null 2>&1; then TS_CMD_REASON="符号链接目标不存在"; return 1; fi
    # 策略 6: ELF 文件 strace 跟踪 exec
    if file "$(realpath -e "$cmd")" 2>&1 | grep -qw ELF; then
        if timeout -s SIGKILL 1 strace "$cmd" --help 2>&1 | head -n 1 | grep -q "^exec.* = 0$"; then
            return 0
        fi
        TS_CMD_REASON="ELF exec 跟踪失败"; return 1
    fi
    # 策略 7: 裸执行成功且无 core
    if timeout -s SIGKILL 1 "$cmd" >>"$log" 2>&1; then
        if _ts_cmd_core_exists "$core_prefix"; then TS_CMD_REASON="段错误 core dumped (裸执行)"; return 1; fi
        return 0
    fi
    # 策略 8: 输出含帮助信息关键词
    if grep -iqw "invalid\|argument\|Unknown\|option\|Usage" "$log" 2>/dev/null; then
        return 0
    fi
    # 策略 9: 脚本文本文件，忽略（不算失败）
    if file "$(realpath -e "$cmd")" 2>&1 | grep -qw "text"; then
        TS_CMD_REASON="script"; return 0
    fi
    # 策略 10: 其余失败
    TS_CMD_REASON="exec 失败 (退出码非0且无成功特征)"; return 1
}
