#!/bin/bash
# 手动单包测试：验证 install -> command -> remove 全流程
# 用法: bash tests/test_single.sh [包名]
set -e

PKG_NAME="${1:-curl}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
LOG_DIR="/tmp/test_single_$(echo "$PKG_NAME" | sed 's/[^a-zA-Z0-9_.-]/_/g')_$$"
trap 'rm -rf "$LOG_DIR"' EXIT
mkdir -p "$LOG_DIR"

RUNNER_SRC="$PROJECT_ROOT/tst_lib/runner_in_container.sh"
cp "$RUNNER_SRC" "$LOG_DIR/runner.sh"
chmod +x "$LOG_DIR/runner.sh"

echo "=== 测试包: $PKG_NAME ==="
echo "=== 日志目录: $LOG_DIR ==="

docker run --rm \
    --cpus 1 \
    --memory 512m \
    -v "$LOG_DIR:/pkgtest/logs" \
    -v "$PROJECT_ROOT/tst_lib/ts_cmd_check.sh:/pkgtest/ts_cmd_check.sh:ro" \
    -e "PKG_NAME=$PKG_NAME" \
    -e "DOCKER_YUM_MIRROR=${DOCKER_YUM_MIRROR:-}" \
    "${DOCKER_TEST_IMAGE:-ocs-pkg-test:latest}" \
    bash /pkgtest/logs/runner.sh 2>&1 | tee "$LOG_DIR/stdout.log"

echo ""
echo "=== 结果 ==="
[ -f "$LOG_DIR/result.txt" ] || { echo "FAIL: 无结果文件"; exit 1; }
cat "$LOG_DIR/result.txt"
grep -q "^INSTALL:PASS$" "$LOG_DIR/result.txt" || { echo "FAIL: 安装未通过"; exit 1; }
! grep -qE "^(INSTALL|COMMAND|SERVICE|REMOVE):FAIL" "$LOG_DIR/result.txt" || { echo "FAIL: 存在失败项"; exit 1; }
echo "PASS: test_single.sh ($PKG_NAME)"
