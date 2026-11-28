#!/bin/bash
# 测试服务测试的三种分支：白名单跳过 / 默认未启用 / 启用但容器无systemd
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT" || exit 1

msg() { echo "$*" >&2; }
err() { echo "ERR: $*" >&2; }
export TST_TS_TOPDIR="$PROJECT_ROOT"
source "$PROJECT_ROOT/tst_lib/ts_docker.sh" || exit 1

RUNNER="$PROJECT_ROOT/tst_lib/runner_in_container.sh"
BASE="/tmp/test_service_$$"
trap 'rm -rf "$BASE"' EXIT
mkdir -p "$BASE"

echo "chrony" > "$BASE/service_white.list"
touch "$BASE/desktop_white.list"

# 预热 repodata 缓存避免 3 个容器重复下载 40MB 元数据
ts_docker_prepare_cache

run_case() {
    local pkg="$1" do_svc="$2" label="$3" expect_pat="$4"
    echo "=== $label (pkg=$pkg DO_SERVICE_TEST=$do_svc) ==="
    local dir="$BASE/$label"
    mkdir -p "$dir"
    cp "$RUNNER" "$dir/runner.sh"
    local -a cache_args=()
    [ -n "$g_docker_cache_dir" ] && [ -d "$g_docker_cache_dir" ] && \
        cache_args=(-v "$g_docker_cache_dir:/pkgtest/dnf_cache:ro")

    docker run --rm --cpus 1 --memory 512m \
        -v "$dir:/pkgtest/logs" \
        -v "$PROJECT_ROOT/tst_lib/ts_cmd_check.sh:/pkgtest/ts_cmd_check.sh:ro" \
        -v "$BASE/service_white.list:/pkgtest/service_white.list:ro" \
        -v "$BASE/desktop_white.list:/pkgtest/desktop_white.list:ro" \
        "${cache_args[@]}" \
        -e "PKG_NAME=$pkg" \
        -e "DESKTOP_WHITE=/pkgtest/desktop_white.list" \
        -e "SERVICE_WHITE=/pkgtest/service_white.list" \
        -e "DO_SERVICE_TEST=$do_svc" \
        -e "DOCKER_YUM_MIRROR=${DOCKER_YUM_MIRROR:-}" \
        "${DOCKER_TEST_IMAGE:-ocs-pkg-test:latest}" \
        bash /pkgtest/logs/runner.sh >/dev/null 2>&1

    grep -E "^(INSTALL|SERVICE|REMOVE):" "$dir/result.txt" || { echo "FAIL: 无 result.txt"; exit 1; }
    grep -qE "$expect_pat" "$dir/result.txt" || { echo "FAIL: 未匹配预期 '$expect_pat'"; exit 1; }
    echo ""
}

run_case chrony no "chrony-white" "^SERVICE:SKIP:需特殊配置$"
run_case rsyslog no "rsyslog-default" "^SERVICE:SKIP:未启用服务测试"
run_case rsyslog yes "rsyslog-nosystemd" "^SERVICE:SKIP:容器无systemd运行$"
echo "PASS: _test_service.sh"
