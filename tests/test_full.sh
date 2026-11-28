#!/bin/bash
# 多包验证：普通包 / 桌面白名单跳过 / 服务白名单跳过
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT" || exit 1

msg() { echo "$*" >&2; }
err() { echo "ERR: $*" >&2; }
export TST_TS_TOPDIR="$PROJECT_ROOT"
source "$PROJECT_ROOT/tst_lib/ts_docker.sh" || exit 1

declare -A WHITE_INFO
WHITE_INFO[desktop]="at-spi2-core"
WHITE_INFO[service]="chrony"
WHITE_INFO[normal]="wget"

BASE_DIR="/tmp/test_full_$$"
trap 'rm -rf "$BASE_DIR"' EXIT
mkdir -p "$BASE_DIR"
echo "at-spi2-core" > "$BASE_DIR/desktop_white.list"
echo "chrony" > "$BASE_DIR/service_white.list"

ts_docker_prepare_cache
RUNNER_SRC="$PROJECT_ROOT/tst_lib/runner_in_container.sh"

pass=0
fail=0
skip=0

for pkg_type in normal desktop service; do
    pkg="${WHITE_INFO[$pkg_type]}"
    log_dir="$BASE_DIR/logs/$pkg_type"
    mkdir -p "$log_dir"

    echo ""
    echo "========================================="
    echo "  测试 $pkg_type: $pkg"

    cp "$RUNNER_SRC" "$log_dir/runner.sh"
    chmod +x "$log_dir/runner.sh"

    local_cache=()
    [ -n "$g_docker_cache_dir" ] && [ -d "$g_docker_cache_dir" ] && \
        local_cache=(-v "$g_docker_cache_dir:/pkgtest/dnf_cache:ro")

    docker run --rm \
        --cpus 1 --memory 512m \
        -v "$log_dir:/pkgtest/logs" \
        -v "$PROJECT_ROOT/tst_lib/ts_cmd_check.sh:/pkgtest/ts_cmd_check.sh:ro" \
        -v "$BASE_DIR/desktop_white.list:/pkgtest/desktop_white.list:ro" \
        -v "$BASE_DIR/service_white.list:/pkgtest/service_white.list:ro" \
        "${local_cache[@]}" \
        -e "PKG_NAME=$pkg" \
        -e "DESKTOP_WHITE=/pkgtest/desktop_white.list" \
        -e "SERVICE_WHITE=/pkgtest/service_white.list" \
        -e "DOCKER_YUM_MIRROR=${DOCKER_YUM_MIRROR:-}" \
        "${DOCKER_TEST_IMAGE:-ocs-pkg-test:latest}" \
        bash /pkgtest/logs/runner.sh 2>&1 | tee "$log_dir/stdout.log"

    echo ""
    echo "  --- 结果 ---"
    cat "$log_dir/result.txt"

    if grep -q "INSTALL:PASS" "$log_dir/result.txt" 2>/dev/null; then
        if [ "$pkg_type" = "desktop" ] && grep -q "COMMAND:SKIP:桌面白名单" "$log_dir/result.txt" 2>/dev/null; then
            skip=$((skip + 1))
            echo "  >>> $pkg_type($pkg): SKIP (桌面白名单, 命令测试正确跳过)"
        elif [ "$pkg_type" = "service" ] && grep -q "SERVICE:SKIP:需特殊配置" "$log_dir/result.txt" 2>/dev/null; then
            skip=$((skip + 1))
            echo "  >>> $pkg_type($pkg): SKIP (服务包, 服务测试正确跳过)"
        elif grep -qE "COMMAND:PASS|COMMAND:SKIP" "$log_dir/result.txt" && \
             grep -qE "REMOVE:PASS|REMOVE:SKIP" "$log_dir/result.txt"; then
            pass=$((pass + 1))
            echo "  >>> $pkg_type($pkg): PASS"
        else
            fail=$((fail + 1))
            echo "  >>> $pkg_type($pkg): FAIL"
        fi
    else
        fail=$((fail + 1))
        echo "  >>> $pkg_type($pkg): FAIL (安装失败)"
    fi
done

echo ""
echo "========================================="
echo "  汇总: PASS=$pass, FAIL=$fail, SKIP=$skip"
echo "========================================="
[ "$pass" -eq 1 ] && [ "$fail" -eq 0 ] && [ "$skip" -eq 2 ] || exit 1
