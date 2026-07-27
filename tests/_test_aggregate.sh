#!/bin/bash
# 测试 ts_aggregate_results 的分类汇总+对账逻辑（不依赖 docker，用构造的假数据）
cd /home/mofan/01_openSource/yum-ci-pkg-test || exit 1

# ts_docker.sh 只依赖 msg/err 两个日志函数；自定义避免 common.sh 的 exit 依赖
msg() { echo "$*"; }
err() { echo "ERR: $*" >&2; }
export TST_TS_TOPDIR=/home/mofan/01_openSource/yum-ci-pkg-test
source tst_lib/ts_docker.sh || exit 1

WORK=/tmp/test_aggregate
rm -rf "$WORK" && mkdir -p "$WORK/logs"

# 包列表：覆盖 通过/桌面跳过/服务跳过/安装失败 四种场景
cat > "$WORK/pkgs.list" << EOF
curl
at-spi2-core
chrony
badpkg-notexist
EOF

echo "at-spi2-core" > "$WORK/desktop.list"
echo "chrony" > "$WORK/service.list"

# ---- 构造各包的 result.txt ----

# curl: 全通过
mkdir -p "$WORK/logs/curl"
cat > "$WORK/logs/curl/result.txt" << EOF
SRC_PKG:curl-8.4.0.src.rpm
BIN_PKG:curl
INSTALL:PASS
COMMAND:PASS
SERVICE:SKIP:包内无systemd unit
REMOVE:PASS
EOF

# at-spi2-core: 桌面白名单跳过命令测试
mkdir -p "$WORK/logs/at-spi2-core"
cat > "$WORK/logs/at-spi2-core/result.txt" << EOF
SRC_PKG:at-spi2-core.src.rpm
BIN_PKG:at-spi2-core
INSTALL:PASS
COMMAND:SKIP:桌面白名单
SERVICE:SKIP:包内无systemd unit
REMOVE:PASS
EOF

# chrony: 服务白名单跳过服务启动
mkdir -p "$WORK/logs/chrony"
cat > "$WORK/logs/chrony/result.txt" << EOF
SRC_PKG:chrony.src.rpm
BIN_PKG:chrony
INSTALL:PASS
COMMAND:PASS
SERVICE:SKIP:需特殊配置
REMOVE:PASS
EOF

# badpkg: 安装失败
mkdir -p "$WORK/logs/badpkg-notexist"
cat > "$WORK/logs/badpkg-notexist/result.txt" << EOF
SRC_PKG:unknown
BIN_PKG:badpkg-notexist
INSTALL:FAIL:No package badpkg-notexist available
COMMAND:SKIP:安装失败
SERVICE:SKIP:安装失败
REMOVE:SKIP:安装失败
EOF

# ---- 调用汇总 ----
ts_aggregate_results "$WORK/pkgs.list" "$WORK/logs" "$WORK" "2"

echo ""
echo "========== TSV 报告 =========="
cat "$WORK"/package-command-result-*.txt
echo ""
echo "========== 失败汇总 =========="
cat "$WORK"/failure-summary-*.txt
