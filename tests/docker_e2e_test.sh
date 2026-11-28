#!/bin/bash
# 端到端验证脚本：通过 ts_docker.sh 库函数测试多包
# 用法: bash tests/docker_e2e_test.sh
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT" || exit 1
export TST_TS_TOPDIR="$PROJECT_ROOT"

TEST_PKGS="curl wget vim-minimal"
WORKDIR="/tmp/ocs_docker_e2e_$$"
g_run_id="e2e-$$"
export g_run_id
trap 'rm -rf "$WORKDIR"' EXIT
mkdir -p "$WORKDIR"

touch "$WORKDIR/desktop_white.list"
touch "$WORKDIR/service_white.list"

source "${TST_TS_TOPDIR}/tst_common/lib/common.sh" || exit 1
source "${TST_TS_TOPDIR}/tst_lib/ts_docker.sh" || exit 1

BASE_IMAGE=$(ts_docker_get_base_image)
ts_docker_build_base_image "$BASE_IMAGE"
ts_docker_prepare_cache

total=0
pass=0
fail=0

for pkg in $TEST_PKGS; do
    total=$((total + 1))
    log_dir="$WORKDIR/logs/$pkg"
    mkdir -p "$log_dir"

    echo ""
    echo "========================================="
    echo "  测试 $total: $pkg"
    echo "========================================="

    exit_code=0
    ts_docker_run_one \
        "$pkg" \
        "$log_dir" \
        "$WORKDIR/desktop_white.list" \
        "$WORKDIR/service_white.list" \
        300 1 512m || exit_code=$?

    if [ -f "$log_dir/result.txt" ]; then
        echo "  --- 结果 ---"
        cat "$log_dir/result.txt"

        if grep -q "INSTALL:PASS" "$log_dir/result.txt" && \
           grep -qE "COMMAND:(PASS|SKIP)" "$log_dir/result.txt" && \
           grep -qE "REMOVE:(PASS|SKIP)" "$log_dir/result.txt"; then
            pass=$((pass + 1))
            echo "  >>> $pkg: PASS"
        else
            fail=$((fail + 1))
            echo "  >>> $pkg: FAIL"
        fi
    else
        fail=$((fail + 1))
        echo "  >>> $pkg: FAIL (无结果文件, exit=$exit_code)"
    fi
done

echo ""
echo "========================================="
echo "  汇总: 总计 $total, 通过 $pass, 失败 $fail"
echo "========================================="
[ "$fail" -eq 0 ] && [ "$pass" -eq "$total" ] || exit 1
