#!/bin/bash
# 统一测试入口
# 用法:
#   bash tests/run_all.sh          # 运行快速离线回归测试（无 Docker/网络依赖）
#   bash tests/run_all.sh --docker # 额外运行真实 Docker 端到端、服务模式与健壮性测试
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT" || exit 1

RUN_DOCKER=0
for arg in "$@"; do
    case "$arg" in
        --docker) RUN_DOCKER=1 ;;
        -h|--help)
            echo "用法: bash tests/run_all.sh [--docker]"
            exit 0
            ;;
        *) echo "未知参数: $arg" >&2; exit 1 ;;
    esac
done

echo ">>> [1/2] 运行离线回归与单元测试..."
bash "$SCRIPT_DIR/test_regression.sh"
bash "$SCRIPT_DIR/_test_aggregate.sh"

if [ "$RUN_DOCKER" -eq 0 ]; then
    echo ""
    echo "ALL OFFLINE CHECKS PASSED. (如需真实容器验证请加 --docker)"
    exit 0
fi

echo ""
echo ">>> [2/2] 运行真实 Docker E2E 与主入口验证..."
export DOCKER_YUM_MIRROR="${DOCKER_YUM_MIRROR:-https://mirrors.tencent.com/opencloudos}"
bash "$SCRIPT_DIR/_build_image.sh"
bash "$SCRIPT_DIR/_test_systemd.sh"
bash "$SCRIPT_DIR/_test_service.sh"
bash "$SCRIPT_DIR/_test_robust.sh"
bash "$SCRIPT_DIR/test_full.sh"

# 验证主入口 command-execute-docker.sh 真实调用：
#   - 常规包 + 桌面白名单 + 服务白名单 + 失败包(--allow-pkg-fail 验证对账与失败日志保留)
#   - --service-test 对 rsyslog 真实 PID1 systemd start/is-active/stop 验证
E2E_WORK="/tmp/yum_ci_main_e2e_$$"
trap 'rm -rf "$E2E_WORK"' EXIT
mkdir -p "$E2E_WORK/out1" "$E2E_WORK/out2"

cat > "$E2E_WORK/pkgs.list" << 'EOF'
tree
at-spi2-core
chrony
badpkg-notexist-999
EOF

echo "=== 主入口测试 1: 并发 + 白名单 + 失败对账 + 失败日志保留 ==="
"$PROJECT_ROOT/tsuite" run testcase/command-execute-docker.sh \
    -j 2 --timeout 180 --allow-pkg-fail \
    --output-dir "$E2E_WORK/out1" \
    "$E2E_WORK/pkgs.list" \
    "$PROJECT_ROOT/testcase/desktop-white.pkg" \
    "$PROJECT_ROOT/testcase/service-white.pkg"

cat "$E2E_WORK/out1"/failure-summary-*.txt
grep -q "通过: 1 | 失败: 1 | 跳过: 2" "$E2E_WORK/out1"/failure-summary-*.txt
grep -q "对账: 通过" "$E2E_WORK/out1"/failure-summary-*.txt
[ -d "$E2E_WORK/out1"/docker-logs-*/badpkg-notexist-999 ] || {
    echo "FAIL: 未保留失败包日志目录" >&2; exit 1
}

echo "=== 主入口测试 2: --service-test 真实 systemd 服务启停 (rsyslog) ==="
echo "rsyslog" > "$E2E_WORK/svc.list"
"$PROJECT_ROOT/tsuite" run testcase/command-execute-docker.sh \
    -j 1 --timeout 180 --service-test --keep-logs \
    --output-dir "$E2E_WORK/out2" \
    "$E2E_WORK/svc.list" \
    "$PROJECT_ROOT/testcase/desktop-white.pkg" \
    "$PROJECT_ROOT/testcase/service-white.pkg"

cat "$E2E_WORK/out2"/package-command-result-*.txt
grep -qE $'\tPASS\tPASS\tPASS\tPASS$' "$E2E_WORK/out2"/package-command-result-*.txt || {
    echo "FAIL: rsyslog --service-test 未全部 PASS" >&2; exit 1
}

echo ""
echo "ALL OFFLINE + DOCKER E2E CHECKS PASSED."
