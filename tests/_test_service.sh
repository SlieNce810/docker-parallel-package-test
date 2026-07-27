#!/bin/bash
# 测试服务测试的三种分支：白名单跳过 / 默认未启用 / 启用但容器无systemd
cd /home/mofan/01_openSource/yum-ci-pkg-test || exit 1

RUNNER="tst_lib/runner_in_container.sh"
BASE=/tmp/test_service
rm -rf "$BASE" && mkdir -p "$BASE"

# 服务白名单含 chrony
echo "chrony" > "$BASE/service_white.list"
touch "$BASE/desktop_white.list"

run_case() {
    local pkg="$1" do_svc="$2" label="$3"
    echo "=== $label (pkg=$pkg DO_SERVICE_TEST=$do_svc) ==="
    local dir="$BASE/$label"
    mkdir -p "$dir"
    cp "$RUNNER" "$dir/runner.sh"
    # 修复 CRLF，避免容器内 bash 报错
    sed -i 's/\r$//' "$dir/runner.sh"
    docker run --rm --cpus 1 --memory 512m \
        -v "$dir:/pkgtest/logs" \
        -v "$(pwd)/tst_lib/ts_cmd_check.sh:/pkgtest/ts_cmd_check.sh:ro" \
        -v "$BASE/service_white.list:/pkgtest/service_white.list:ro" \
        -v "$BASE/desktop_white.list:/pkgtest/desktop_white.list:ro" \
        -e "PKG_NAME=$pkg" \
        -e "DESKTOP_WHITE=/pkgtest/desktop_white.list" \
        -e "SERVICE_WHITE=/pkgtest/service_white.list" \
        -e "DO_SERVICE_TEST=$do_svc" \
        ocs-pkg-test:latest bash /pkgtest/logs/runner.sh >/dev/null 2>&1
    # 只看关键行
    grep -E "^(INSTALL|SERVICE|REMOVE):" "$dir/result.txt" 2>/dev/null || echo "(无 result.txt)"
    echo ""
}

# 场景1: chrony 在服务白名单 → SKIP:需特殊配置
run_case chrony no "chrony-白名单"
# 场景2: rsyslog 有 service，非白名单，默认 → SKIP:未启用服务测试
run_case rsyslog no "rsyslog-默认"
# 场景3: rsyslog 启用服务测试，但 minimal 镜像无 systemd → SKIP:容器无systemd
run_case rsyslog yes "rsyslog-启用服务测试"
