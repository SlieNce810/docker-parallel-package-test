#!/bin/bash
# 测试 ts_aggregate_results 的分类汇总+对账逻辑（不依赖 docker，用构造的假数据）
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT" || exit 1

msg() { echo "$*" >&2; }
err() { echo "ERR: $*" >&2; }
export TST_TS_TOPDIR="$PROJECT_ROOT"
source "$PROJECT_ROOT/tst_lib/ts_docker.sh" || exit 1

WORK="/tmp/test_aggregate_$$"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/logs"

# 包列表：覆盖 通过/桌面跳过/服务跳过/安装失败 四种场景
cat > "$WORK/pkgs.list" << 'EOF'
curl
at-spi2-core
chrony
badpkg-notexist
EOF

echo "at-spi2-core" > "$WORK/desktop.list"
echo "chrony" > "$WORK/service.list"

mkdir -p "$WORK/logs/curl"
cat > "$WORK/logs/curl/result.txt" << 'EOF'
SRC_PKG:curl-8.4.0.src.rpm
BIN_PKG:curl
INSTALL:PASS
COMMAND:PASS
SERVICE:SKIP:包内无systemd unit
REMOVE:PASS
EOF

mkdir -p "$WORK/logs/at-spi2-core"
cat > "$WORK/logs/at-spi2-core/result.txt" << 'EOF'
SRC_PKG:at-spi2-core.src.rpm
BIN_PKG:at-spi2-core
INSTALL:PASS
COMMAND:SKIP:桌面白名单
SERVICE:SKIP:包内无systemd unit
REMOVE:PASS
EOF

mkdir -p "$WORK/logs/chrony"
cat > "$WORK/logs/chrony/result.txt" << 'EOF'
SRC_PKG:chrony.src.rpm
BIN_PKG:chrony
INSTALL:PASS
COMMAND:PASS
SERVICE:SKIP:需特殊配置
REMOVE:PASS
EOF

mkdir -p "$WORK/logs/badpkg-notexist"
cat > "$WORK/logs/badpkg-notexist/result.txt" << 'EOF'
SRC_PKG:unknown
BIN_PKG:badpkg-notexist
INSTALL:FAIL:No package badpkg-notexist available
COMMAND:SKIP:安装失败
SERVICE:SKIP:安装失败
REMOVE:SKIP:安装失败
EOF

ts_aggregate_results "$WORK/pkgs.list" "$WORK/logs" "$WORK" "2"

echo ""
echo "========== TSV 报告 =========="
cat "$g_docker_last_tsv"
echo ""
echo "========== 失败汇总 =========="
cat "$g_docker_last_summary"

[ "$g_docker_last_total" -eq 4 ] || { echo "FAIL: total=$g_docker_last_total != 4"; exit 1; }
[ "$g_docker_last_pass" -eq 1 ] || { echo "FAIL: pass=$g_docker_last_pass != 1"; exit 1; }
[ "$g_docker_last_fail" -eq 1 ] || { echo "FAIL: fail=$g_docker_last_fail != 1"; exit 1; }
[ "$g_docker_last_skip" -eq 2 ] || { echo "FAIL: skip=$g_docker_last_skip != 2"; exit 1; }
grep -q "对账: 通过" "$g_docker_last_summary" || { echo "FAIL: 缺少对账通过"; exit 1; }
echo "PASS: _test_aggregate.sh"
