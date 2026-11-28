#!/bin/bash
# 离线快速回归测试集（无网络/镜像拉取依赖，可用于本地开发与 CI 门禁）
# 覆盖：语法检查、CRLF 检查、tsuite 集成、ts_cmd_check 判定策略、
#       ts_docker 工具函数、UNKNOWN->FAIL 对账、偏差B 逐命令原因、CLI 参数与包过滤
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT" || exit 1

PASS_CNT=0
FAIL_CNT=0
WORK="/tmp/yum_ci_reg_$$"
REPORT_BAK=""
[ -f "$PROJECT_ROOT/logs/report.result" ] && REPORT_BAK="$WORK/report.result.bak"
_cleanup_reg() {
    if [ -n "$REPORT_BAK" ] && [ -f "$REPORT_BAK" ]; then
        cp -f "$REPORT_BAK" "$PROJECT_ROOT/logs/report.result"
    fi
    rm -rf "$WORK"
}
trap _cleanup_reg EXIT
mkdir -p "$WORK"
[ -n "$REPORT_BAK" ] && cp -f "$PROJECT_ROOT/logs/report.result" "$REPORT_BAK"

ok()   { PASS_CNT=$((PASS_CNT + 1)); echo "  [PASS] $*"; }
fail() { FAIL_CNT=$((FAIL_CNT + 1)); echo "  [FAIL] $*" >&2; }

assert_eq() {
    local got="$1" want="$2" label="$3"
    if [ "$got" = "$want" ]; then ok "$label"; else fail "$label (got='$got' want='$want')"; fi
}

echo "=== 1. Shell 语法检查 (bash -n) & CRLF 检查 ==="
syntax_err=0
crlf_err=0
for f in \
    testcase/command-execute-docker.sh \
    tst_lib/ts_docker.sh \
    tst_lib/runner_in_container.sh \
    tst_lib/ts_cmd_check.sh \
    tst_lib/ts_common.sh \
    tests/*.sh; do
    if ! bash -n "$f"; then
        echo "  语法错误: $f" >&2
        syntax_err=1
    fi
    if grep -q $'\r' "$f"; then
        echo "  存在 CRLF: $f" >&2
        crlf_err=1
    fi
done
[ "$syntax_err" -eq 0 ] && ok "所有 shell 脚本 bash -n 通过" || fail "存在语法错误"
[ "$crlf_err" -eq 0 ] && ok "所有 shell 脚本无 CRLF 换行" || fail "存在 CRLF 换行"
if grep -q $'\r' tst_lib/Dockerfile.template; then
    fail "Dockerfile.template 存在 CRLF"
else
    ok "Dockerfile.template 无 CRLF"
fi

echo "=== 2. tsuite 用例元信息检查 ==="
tsuite_out=$(TST_TS_SYSDIR="$WORK/.ts.sysdir" "$PROJECT_ROOT/tsuite" list 2>/dev/null || true)
if printf '%s\n' "$tsuite_out" | grep -qE 'command-execute-docker\b'; then
    ok "tsuite list 正确识别 command-execute-docker"
else
    fail "tsuite list 未正确显示 command-execute-docker"
fi

echo "=== 3. ts_cmd_check.sh 共享判定库测试 ==="
(
    export TST_COMMAND_SKIP_CORE_PATTERN_WRITE=1
    source "$PROJECT_ROOT/tst_lib/ts_cmd_check.sh"

    # 3.1 --help 成功
    cat > "$WORK/cmd_help.sh" << 'EOF'
#!/bin/bash
if [ "$1" = "--help" ]; then echo "usage: test"; exit 0; fi
exit 1
EOF
    chmod +x "$WORK/cmd_help.sh"
    if ts_cmd_check_one "$WORK/cmd_help.sh" "$WORK" "t1"; then
        :
    else
        echo "cmd_help fail: $TS_CMD_REASON" >&2; exit 1
    fi

    # 3.2 脚本文本文件（策略9: 非0退出但为 text -> PASS）
    cat > "$WORK/cmd_script.sh" << 'EOF'
#!/bin/bash
exit 42
EOF
    chmod +x "$WORK/cmd_script.sh"
    if ts_cmd_check_one "$WORK/cmd_script.sh" "$WORK" "t2" && [ "$TS_CMD_REASON" = "script" ]; then
        :
    else
        echo "cmd_script unexpected: $TS_CMD_REASON" >&2; exit 1
    fi

    # 3.3 符号链接目标不存在（策略5）
    ln -sf "$WORK/not_exist_target" "$WORK/broken_link"
    if ! ts_cmd_check_one "$WORK/broken_link" "$WORK" "t3" && [ "$TS_CMD_REASON" = "符号链接目标不存在" ]; then
        :
    else
        echo "broken_link unexpected: $TS_CMD_REASON" >&2; exit 1
    fi

    # 3.4 模拟缺库报错（策略4）
    cat > "$WORK/cmd_nolib.sh" << 'EOF'
#!/bin/bash
echo "error while loading shared libraries: libfoo.so.1: cannot open shared object file" >&2
exit 127
EOF
    chmod +x "$WORK/cmd_nolib.sh"
    if ! ts_cmd_check_one "$WORK/cmd_nolib.sh" "$WORK" "t4" && echo "$TS_CMD_REASON" | grep -q "缺库 libfoo.so.1"; then
        :
    else
        echo "cmd_nolib unexpected: $TS_CMD_REASON" >&2; exit 1
    fi
) && ok "ts_cmd_check_one 策略 1/4/5/9 全部符合预期" || fail "ts_cmd_check_one 测试失败"

echo "=== 4. ts_docker.sh 核心函数单元测试 ==="
(
    # 故意将 msg 模拟到 stdout，验证 ts_docker_get_base_image 不会污染 stdout
    msg() { echo "[MSG] $*"; }
    err() { echo "[ERR] $*" >&2; }
    export TST_TS_TOPDIR="$PROJECT_ROOT"
    source "$PROJECT_ROOT/tst_lib/ts_docker.sh"

    # 4.1 get_base_image 输出纯净单行
    unset DOCKER_BASE_IMAGE
    img_out=$(ts_docker_get_base_image)
    line_cnt=$(printf '%s\n' "$img_out" | wc -l)
    [ "$line_cnt" -eq 1 ] && [ -n "$img_out" ] || { echo "get_base_image polluted: '$img_out'" >&2; exit 1; }

    # 4.2 容器名合法化（处理 + : 等特殊字符及 run_id 隔离）
    g_run_id="20261128-001"
    cn1=$(_ts_docker_make_container_name "gcc-c++")
    cn2=$(_ts_docker_make_container_name "dvd+rw-tools")
    cn3=$(_ts_docker_make_container_name "1:epoch-pkg.x86_64")
    for cn in "$cn1" "$cn2" "$cn3"; do
        echo "$cn" | grep -qE '^ocs_test_[a-zA-Z0-9_.-]+$' || { echo "invalid container name: $cn" >&2; exit 1; }
    done
    [ "$cn1" != "$cn2" ] || { echo "container name collision" >&2; exit 1; }

    # 4.3 信号量并发控制与幂等销毁（重复销毁 & 未初始化销毁）
    ts_docker_destroy_semaphore
    ts_docker_init_semaphore 3
    ts_docker_acquire_slot
    ts_docker_acquire_slot
    ts_docker_release_slot
    ts_docker_release_slot
    ts_docker_destroy_semaphore
    ts_docker_destroy_semaphore

    # 4.4 聚合与对账：覆盖 UNKNOWN->FAIL、偏差B 逐命令原因、CRLF、单包只归首个失败步骤
    mkdir -p "$WORK/agg/logs"
    printf 'pkg_ok\r\npkg_missing\r\npkg_partial\r\npkg_cmdfail\r\npkg_desk\r\npkg_svc\r\n' > "$WORK/agg/pkgs.list"

    mkdir -p "$WORK/agg/logs/pkg_ok"
    printf 'SRC_PKG:ok.src.rpm\nBIN_PKG:pkg_ok\nINSTALL:PASS\nCOMMAND:PASS\nSERVICE:SKIP:包内无systemd unit\nREMOVE:PASS\n' > "$WORK/agg/logs/pkg_ok/result.txt"

    # pkg_missing: 无 result.txt -> UNKNOWN -> 计入安装失败
    # pkg_partial: 仅 INSTALL:PASS -> command UNKNOWN -> 计入命令失败
    mkdir -p "$WORK/agg/logs/pkg_partial"
    printf 'SRC_PKG:partial.src.rpm\nBIN_PKG:pkg_partial\nINSTALL:PASS\n' > "$WORK/agg/logs/pkg_partial/result.txt"

    # pkg_cmdfail: 偏差B 2 条命令失败 + REMOVE 失败 -> 仅计入命令失败（首个失败步骤）
    mkdir -p "$WORK/agg/logs/pkg_cmdfail"
    printf 'SRC_PKG:cf.src.rpm\nBIN_PKG:pkg_cmdfail\nINSTALL:PASS\nCOMMAND:FAIL:2/3 失败: /usr/bin/a|段错误 core dumped;;/usr/bin/b|缺库 libx.so.1\nSERVICE:SKIP:包内无systemd unit\nREMOVE:FAIL:scriptlet failed\n' > "$WORK/agg/logs/pkg_cmdfail/result.txt"

    mkdir -p "$WORK/agg/logs/pkg_desk"
    printf 'SRC_PKG:desk.src.rpm\nBIN_PKG:pkg_desk\nINSTALL:PASS\nCOMMAND:SKIP:桌面白名单\nSERVICE:SKIP:包内无systemd unit\nREMOVE:PASS\n' > "$WORK/agg/logs/pkg_desk/result.txt"

    mkdir -p "$WORK/agg/logs/pkg_svc"
    printf 'SRC_PKG:svc.src.rpm\nBIN_PKG:pkg_svc\nINSTALL:PASS\nCOMMAND:PASS\nSERVICE:SKIP:需特殊配置\nREMOVE:PASS\n' > "$WORK/agg/logs/pkg_svc/result.txt"

    ts_aggregate_results "$WORK/agg/pkgs.list" "$WORK/agg/logs" "$WORK/agg/out" "4" >/dev/null 2>&1

    [ "$g_docker_last_total" -eq 6 ] || { echo "total=$g_docker_last_total" >&2; exit 1; }
    [ "$g_docker_last_pass" -eq 1 ]  || { echo "pass=$g_docker_last_pass" >&2; exit 1; }
    [ "$g_docker_last_fail" -eq 3 ]  || { echo "fail=$g_docker_last_fail" >&2; exit 1; }
    [ "$g_docker_last_skip" -eq 2 ]  || { echo "skip=$g_docker_last_skip" >&2; exit 1; }
    grep -q "【安装失败】(1)" "$g_docker_last_summary" || { echo "missing install_fail(1)" >&2; exit 1; }
    grep -q "【命令测试失败】(2)" "$g_docker_last_summary" || { echo "missing cmd_fail(2)" >&2; exit 1; }
    grep -q "【卸载失败】(0)" "$g_docker_last_summary" || { echo "remove_fail should be 0 (counted once)" >&2; exit 1; }
    grep -q "命令: /usr/bin/a 原因: 段错误 core dumped" "$g_docker_last_summary" || { echo "missing per-cmd a" >&2; exit 1; }
    grep -q "命令: /usr/bin/b 原因: 缺库 libx.so.1" "$g_docker_last_summary" || { echo "missing per-cmd b" >&2; exit 1; }
    grep -q "对账: 通过" "$g_docker_last_summary" || { echo "reconcile failed" >&2; exit 1; }
) && ok "ts_docker.sh 镜像/容器名/信号量/聚合对账单元测试通过" || fail "ts_docker.sh 单元测试失败"

echo "=== 5. command-execute-docker.sh CLI 与包过滤测试 ==="
if "$PROJECT_ROOT/testcase/command-execute-docker.sh" --help >/dev/null 2>&1; then
    ok "--help 正常退出 0"
else
    fail "--help 未返回 0"
fi

# 包过滤测试（抽出函数逻辑验证）
printf '# comment\r\ntree\r\ntree\r\ngcc-c++\r\npython3.11\r\nfoo-debuginfo\r\nbar-debuginfo-1.0.x86_64\r\nbaz-debugsource.x86_64\r\nq.i386\r\nw.i686\r\nlivepatch-kernel-5.10\r\n' > "$WORK/raw.list"
awk '
    { gsub(/\r/, "") }
    NF && $1 !~ /^#/ &&
    $1 !~ /livepatch-kernel-/ &&
    $1 !~ /-debuginfo(-|\.|$)/ &&
    $1 !~ /-debugsource(-|\.|$)/ &&
    $1 !~ /[.]i[3-6]86$/ && !seen[$1]++ { print $1 }
' "$WORK/raw.list" > "$WORK/filtered.list"
got_filtered=$(tr '\n' ',' < "$WORK/filtered.list")
assert_eq "$got_filtered" "tree,gcc-c++,python3.11," "包过滤去除 debuginfo/debugsource/i386/livepatch/CRLF/重复项"

# 如果宿主机 Docker 可用，验证 CLI 卫语句 & 空列表端到端对账
if docker info >/dev/null 2>&1; then
    rc=0
    timeout 5 "$PROJECT_ROOT/testcase/command-execute-docker.sh" -j >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ] && ok "-j 缺参安全拒绝且不死循环 (rc=$rc)" || fail "-j 缺参异常 (rc=$rc)"

    rc=0
    "$PROJECT_ROOT/testcase/command-execute-docker.sh" --unknown-opt "$WORK/raw.list" >/dev/null 2>&1 || rc=$?
    [ "$rc" -ne 0 ] && ok "未知选项安全报错 (rc=$rc)" || fail "未知选项未报错"

    # 空过滤列表端到端（0 包不应起容器，直接出 0 对账报告）
    printf '# only comments\nfoo-debuginfo\n' > "$WORK/empty_after_filter.list"
    mkdir -p "$WORK/empty_out"
    if "$PROJECT_ROOT/testcase/command-execute-docker.sh" --output-dir "$WORK/empty_out" "$WORK/empty_after_filter.list" >/dev/null 2>&1; then
        if grep -q "通过(0) + 失败(0) + 跳过(0) = 待测总数(0)" "$WORK/empty_out"/failure-summary-*.txt 2>/dev/null; then
            ok "空过滤列表安全跳过容器并产出 0 包对账报告"
        else
            fail "空过滤列表未生成预期对账报告"
        fi
    else
        fail "空过滤列表执行失败"
    fi
else
    echo "  [SKIP] 当前环境无可用 Docker daemon，跳过 CLI 容器前置检查"
fi

echo ""
echo "========================================="
echo "回归测试结果: PASS=$PASS_CNT, FAIL=$FAIL_CNT"
echo "========================================="
[ "$FAIL_CNT" -eq 0 ] || exit 1
