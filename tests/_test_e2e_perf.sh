#!/bin/bash
# 任务6 端到端验证 + 性能对比（精简版：6个轻量包）
cd /home/mofan/01_openSource/yum-ci-pkg-test || exit 1

msg() { echo "$*"; }
err() { echo "ERR: $*" >&2; }
export TST_TS_TOPDIR=/home/mofan/01_openSource/yum-ci-pkg-test
source tst_lib/ts_docker.sh || exit 1

BASE=/tmp/test_e2e
rm -rf "$BASE" && mkdir -p "$BASE"
touch "$BASE/desktop.list"
echo "tree" > "$BASE/service.list"

# 6 个轻量包
PKGS="tree bc less unzip gzip tar"
TIMEOUT=120

# ---- 1. Docker 并发 ----
echo "========== Docker 并发 (-j 3) =========="
start=$(date +%s)
g_docker_workdir="$BASE"
ts_docker_init_semaphore 3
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
echo "Docker并发耗时: ${docker_elapsed}s (共 $total 包)"

ts_aggregate_results <(echo "$PKGS" | tr ' ' '\n') "$BASE/logs" "$BASE" "3"
echo ""
cat "$BASE"/failure-summary-*.txt
echo ""

# ---- 2. 串行基线 ----
echo "========== 串行基线 =========="
BASE2=/tmp/test_e2e_serial
rm -rf "$BASE2" && mkdir -p "$BASE2/logs"
start=$(date +%s)
for pkg in $PKGS; do
    mkdir -p "$BASE2/logs/$pkg"
    ts_docker_run_one "$pkg" "$BASE2/logs/$pkg" \
        "$BASE/desktop.list" "$BASE/service.list" \
        "$TIMEOUT" 1 512m >/dev/null 2>&1 || true
done
end=$(date +%s)
serial_elapsed=$((end - start))
echo "串行耗时: ${serial_elapsed}s (共 $total 包)"
echo ""

# ---- 3. 对比 ----
echo "========== 性能对比 =========="
echo "待测包数: $total"
echo "Docker并发(-j3): ${docker_elapsed}s"
echo "串行基线:        ${serial_elapsed}s"
if [ "$serial_elapsed" -gt 0 ] && [ "$docker_elapsed" -gt 0 ]; then
    speedup=$(awk "BEGIN{printf \"%.2f\", $serial_elapsed/$docker_elapsed}")
    echo "加速比: ${speedup}x"
fi
