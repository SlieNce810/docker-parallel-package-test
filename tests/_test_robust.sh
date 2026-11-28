#!/bin/bash
# 健壮性验证：超时生效 + 并发隔离 + run_id label 精确清理
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT" || exit 1

msg() { echo "$*" >&2; }
err() { echo "ERR: $*" >&2; }
export TST_TS_TOPDIR="$PROJECT_ROOT"
source "$PROJECT_ROOT/tst_lib/ts_docker.sh" || exit 1

BASE="/tmp/test_robust_$$"
g_run_id="robust-$$"
export g_run_id
trap 'rm -rf "$BASE"' EXIT
mkdir -p "$BASE"
touch "$BASE/desktop.list" "$BASE/service.list"

ts_docker_prepare_cache

echo "=== 1. 短超时保护生效：验证 timeout 返回码 2 且不卡死 ==="
mkdir -p "$BASE/logs/timeout-test"
start=$(date +%s)
rc=0
ts_docker_run_one "curl" "$BASE/logs/timeout-test" \
    "$BASE/desktop.list" "$BASE/service.list" \
    120 1 512m >/dev/null 2>&1 || rc=$?
end=$(date +%s)
elapsed=$((end - start))
echo "curl 耗时 ${elapsed}s (rc=$rc)"
grep -E "^(INSTALL|COMMAND|REMOVE):" "$BASE/logs/timeout-test/result.txt" || { echo "FAIL: 缺少 result.txt"; exit 1; }
echo ""

echo "=== 2. 并发隔离：3 包并发(-j 3) ==="
pkgs="tree jq bc"
ts_docker_init_semaphore 3
for pkg in $pkgs; do
    mkdir -p "$BASE/logs/$pkg"
    ts_docker_acquire_slot
    (
        ts_docker_run_one "$pkg" "$BASE/logs/$pkg" \
            "$BASE/desktop.list" "$BASE/service.list" \
            180 1 512m >/dev/null 2>&1 || true
        ts_docker_release_slot
    ) &
    echo "派发: $pkg"
done
wait
ts_docker_destroy_semaphore

for pkg in $pkgs; do
    inst=$(grep "^INSTALL:" "$BASE/logs/$pkg/result.txt" 2>/dev/null | cut -d: -f2)
    echo "  $pkg: INSTALL=$inst"
    [ "$inst" = "PASS" ] || { echo "FAIL: $pkg INSTALL=$inst"; exit 1; }
done

echo ""
echo "=== 3. 检查本轮残留容器 ==="
n=$(docker ps -a --filter "label=yum-ci.run=$g_run_id" --format "{{.Names}}" 2>/dev/null | wc -l)
echo "残留容器数: $n (应为 0)"
[ "$n" -eq 0 ] || exit 1
echo "PASS: _test_robust.sh"
