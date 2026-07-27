#!/bin/bash
# 手动单包测试：验证 install -> command -> remove 全流程
# 用法: bash tests/test_single.sh [包名]
set -e

PKG_NAME="${1:-curl}"
LOG_DIR="/tmp/test_single_$(echo $PKG_NAME | tr '.' '_')"
rm -rf "$LOG_DIR" && mkdir -p "$LOG_DIR"

# runner 脚本在 tst_lib 目录下
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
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
    ocs-pkg-test:latest \
    bash /pkgtest/logs/runner.sh 2>&1 | tee "$LOG_DIR/stdout.log"

echo ""
echo "=== 结果 ==="
cat "$LOG_DIR/result.txt" 2>/dev/null || echo "无结果文件"
