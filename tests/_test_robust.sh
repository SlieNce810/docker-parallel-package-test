#!/bin/bash
# 任务5健壮性验证：超时生效 + 并发隔离
cd /home/mofan/01_openSource/yum-ci-pkg-test || exit 1

msg() { echo "$*"; }
err() { echo "ERR: $*" >&2; }
export TST_TS_TOPDIR=/home/mofan/01_openSource/yum-ci-pkg-test
source tst_lib/ts_docker.sh || exit 1

BASE=/tmp/test_robust
rm -rf "$BASE" && mkdir -p "$BASE"
touch "$BASE/desktop.list" "$BASE/service.list"

echo "=== 1. 超时生效：curl 设 timeout=10 ==="
mkdir -p "$BASE/logs/timeout-test"
start=$(date +%s)
ts_docker_run_one "curl" "$BASE/logs/timeout-test" \
    "$BASE/desktop.list" "$BASE/service.list" \
    10 1 512m >/dev/null 2>&1
end=$(date +%s)
elapsed=$((end - start))
echo "curl 耗时 ${elapsed}s (timeout=10s，正常完成不会卡死)"
grep -E "^(INSTALL|COMMAND|REMOVE):" "$BASE/logs/timeout-test/result.txt" 2>/dev/null || echo "(无 result)"
echo ""

echo "=== 2. 并发隔离：3 包并发(-j 3) ==="
pkgs="curl wget vim-minimal"
g_docker_workdir="$BASE"
ts_docker_init_semaphore 3
for pkg in $pkgs; do
    mkdir -p "$BASE/logs/$pkg"
    ts_docker_acquire_slot
    (
        ts_docker_run_one "$pkg" "$BASE/logs/$pkg" \
            "$BASE/desktop.list" "$BASE/service.list" \
            300 1 512m >/dev/null 2>&1 || true
        ts_docker_release_slot
    ) &
    echo "派发: $pkg"
done
echo "等待完成..."
wait
ts_docker_destroy_semaphore
echo ""
echo "各包结果:"
for pkg in $pkgs; do
    inst=$(grep "^INSTALL:" "$BASE/logs/$pkg/result.txt" 2>/dev/null | cut -d: -f2)
    echo "  $pkg: INSTALL=$inst"
done
echo ""
echo "=== 检查残留容器 ==="
n=$(docker ps -a --filter "name=^ocs_test_" --format "{{.Names}}" 2>/dev/null | wc -l)
echo "残留 ocs_test_ 容器数: $n (应为 0)"
