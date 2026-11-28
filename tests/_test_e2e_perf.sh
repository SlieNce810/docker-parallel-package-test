#!/bin/bash
# 端到端验证 + 性能对比（6个轻量包，预热 repodata 缓存后对比 -j1 与 -j4）
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT" || exit 1

msg() { echo "$*" >&2; }
err() { echo "ERR: $*" >&2; }
export TST_TS_TOPDIR="$PROJECT_ROOT"
source "$PROJECT_ROOT/tst_lib/ts_docker.sh" || exit 1

BASE="/tmp/test_e2e_perf_$$"
BASE2="/tmp/test_e2e_serial_$$"
trap 'rm -rf "$BASE" "$BASE2"' EXIT
mkdir -p "$BASE" "$BASE2/logs"
touch "$BASE/desktop.list"
touch "$BASE/service.list"

PKGS="tree jq less nano bc cpio"
TIMEOUT=150
JOBS="${1:-4}"

BASE_IMAGE=$(ts_docker_get_base_image)
ts_docker_build_base_image "$BASE_IMAGE"
ts_docker_prepare_cache

echo "========== Docker 并发 (-j $JOBS) =========="
g_run_id="perf-p-$$"
export g_run_id
start=$(date +%s)
ts_docker_init_semaphore "$JOBS"
total=0
for pkg in $PKGS; do
    total=$((total + 1))
    mkdir -p "$BASE/logs/$pkg"
    ts_docker_acquire_slot
    (
        ts_docker_run_one "$pkg" "$BASE/logs/$pkg" \
            "$BASE/desktop.list" "$BASE/service.list" \
            "$TIMEOUT" 1 512m >/dev/null 2>&1 || true
        ts_docker_release_slot
    ) &
done
wait
ts_docker_destroy_semaphore
end=$(date +%s)
docker_elapsed=$((end - start))
echo "Docker 并发(-j $JOBS) 耗时: ${docker_elapsed}s (共 $total 包)"

ts_aggregate_results <(echo "$PKGS" | tr ' ' '\n') "$BASE/logs" "$BASE" "$JOBS"
cat "$g_docker_last_summary"
echo ""

echo "========== 串行基线 (-j 1) =========="
g_run_id="perf-s-$$"
export g_run_id
start=$(date +%s)
for pkg in $PKGS; do
    mkdir -p "$BASE2/logs/$pkg"
    ts_docker_run_one "$pkg" "$BASE2/logs/$pkg" \
        "$BASE/desktop.list" "$BASE/service.list" \
        "$TIMEOUT" 1 512m >/dev/null 2>&1 || true
done
end=$(date +%s)
serial_elapsed=$((end - start))
echo "串行基线(-j 1) 耗时: ${serial_elapsed}s (共 $total 包)"
ts_aggregate_results <(echo "$PKGS" | tr ' ' '\n') "$BASE2/logs" "$BASE2" "1"
echo ""

echo "========== 性能对比 =========="
echo "待测包数: $total"
echo "Docker并发(-j${JOBS}): ${docker_elapsed}s"
echo "串行基线(-j1):        ${serial_elapsed}s"
if [ "$serial_elapsed" -gt 0 ] && [ "$docker_elapsed" -gt 0 ]; then
    speedup=$(awk "BEGIN{printf \"%.2f\", $serial_elapsed/$docker_elapsed}")
    echo "加速比: ${speedup}x"
fi
