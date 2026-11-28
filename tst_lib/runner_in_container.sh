#!/bin/bash
# 容器内测试脚本
# 环境变量:
#   PKG_NAME      - 待测软件包名（如 curl-7.61.1.x86_64）
#   DESKTOP_WHITE - 桌面白名单文件路径（可选，跳过命令测试）
#   SERVICE_WHITE - 服务白名单文件路径（可选，跳过服务测试）
#   DO_SERVICE_TEST - 是否执行服务测试（yes/no）
# 所有日志写入 /pkgtest/logs/
# 注：用 /pkgtest 而非 /tmp，因为服务测试模式下 systemd 作 PID 1 会挂 tmpfs 到 /tmp，
# 遮蔽 /tmp 下的 bind mount（缺陷1修复过程中实测发现）。

set -e

# 容器内禁止写 /proc/sys/kernel/core_pattern（非命名空间化，特权容器会污染宿主机）
export TST_COMMAND_SKIP_CORE_PATTERN_WRITE=1

# 复用共享判定策略（偏差A）：消除与 ts_common.sh::test_command_execute 的重复/漂移。
TS_CMD_CHECK_LIB="${TS_CMD_CHECK_LIB:-/pkgtest/ts_cmd_check.sh}"
# shellcheck disable=SC1091
[ -f "$TS_CMD_CHECK_LIB" ] && source "$TS_CMD_CHECK_LIB" || { echo "ERROR: 缺少 $TS_CMD_CHECK_LIB" >&2; exit 1; }

pkg_name="$PKG_NAME"
log_dir="/pkgtest/logs"
result_file="$log_dir/result.txt"
msg() { echo "[$(date +%H:%M:%S)] $*"; }

# 若指定了备用镜像源（如 --mirror tencent），在容器私有副本内替换 repo baseurl
if [ -n "${DOCKER_YUM_MIRROR:-}" ]; then
    for _rf in /etc/yum.repos.d/*.repo; do
        [ -f "$_rf" ] && sed -i "s|https\?://mirrors\.opencloudos\.tech/opencloudos|${DOCKER_YUM_MIRROR%/}|g" "$_rf" 2>/dev/null || true
    done
fi

# 如果宿主机挂载了预热的 repodata 缓存，复制到容器私有 /var/cache/dnf
# 避免 N 个容器并发重复下载元数据，同时保持各自可写缓存目录零锁竞争
if [ -d /pkgtest/dnf_cache ] && [ -n "$(ls -A /pkgtest/dnf_cache 2>/dev/null)" ]; then
    mkdir -p /var/cache/dnf
    cp -a /pkgtest/dnf_cache/. /var/cache/dnf/ 2>/dev/null || true
    msg "已加载预热 yum repodata 缓存"
fi

# 初步提取短包名（安装成功后会通过 rpm -q --qf '%{NAME}' 精确纠正，
# 避免 python3.11 / curl-7.61.1.x86_64 被 sed 's/\..*//' 截断）
pkg_short=$(echo "$pkg_name" | sed -E 's/\.(x86_64|aarch64|noarch|i[3-6]86)$//')


# ================================================================
# 步骤 1: 安装
# ================================================================
msg "1. 安装 $pkg_name"

install_ok=0
if echo "$pkg_name" | grep -qE "module\+|module_"; then
    msg "检测到 module 软件包，尝试启用模块流"
    module_pkg=$(dnf module provides "$pkg_name" 2>/dev/null | grep "^Module" | uniq | awk '{print $3}' | head -n 1 || true)
    if [ -n "$module_pkg" ]; then
        if ! dnf module enable -y "$module_pkg" >> "$log_dir/install.log" 2>&1; then
            module_main="${module_pkg%%:*}"
            dnf module reset -y "$module_main" >> "$log_dir/install.log" 2>&1 || true
            dnf module enable -y "$module_pkg" >> "$log_dir/install.log" 2>&1 || true
        fi
    fi
    if dnf install -y "$pkg_name" >> "$log_dir/install.log" 2>&1; then
        install_ok=1
    fi
else
    for _try in 1 2; do
        if yum install -y --setopt=minrate=200 --setopt=timeout=45 "$pkg_name" > "$log_dir/install.log" 2>&1; then
            if ! grep -q "scriptlet failed" "$log_dir/install.log" 2>/dev/null; then
                install_ok=1
            fi
            break
        fi
        # 仅在镜像站网络/下载瞬断时重试 1 次，避免掩盖真实依赖或包错误
        if [ "$_try" -eq 1 ] && grep -qE "Error downloading packages|Curl error|Cannot download" "$log_dir/install.log" 2>/dev/null; then
            msg "下载受镜像网络波动影响，1s 后重试安装 $pkg_name ..."
            sleep 1
            continue
        fi
        break
    done
fi

if [ "$install_ok" -eq 1 ]; then
    # 精确查询 RPM 的 %{NAME} 与 %{SOURCERPM}
    rpm_name=$(rpm -q --qf '%{NAME}\n' "$pkg_name" 2>/dev/null | head -1 || true)
    [ -n "$rpm_name" ] && pkg_short="$rpm_name"

    src_pkg=$(rpm -q --qf '%{SOURCERPM}\n' "$pkg_name" 2>/dev/null | head -1 || true)
    if [ -z "$src_pkg" ] || [ "$src_pkg" = "(none)" ]; then
        src_pkg=$(rpm -qi "$pkg_name" 2>/dev/null | grep -i "Source RPM" | head -1 | awk '{print $NF}' || true)
    fi
    [ -z "$src_pkg" ] && src_pkg="unknown"

    printf "SRC_PKG:%s\nBIN_PKG:%s\nINSTALL:PASS\n" "$src_pkg" "$pkg_name" > "$result_file"
    msg "安装成功: name=$pkg_short src=$src_pkg"
else
    reason=$(grep -m1 -E "Error|conflict|requires|scriptlet failed|No match for argument" "$log_dir/install.log" 2>/dev/null || echo "yum install 返回非0")
    cat > "$result_file" << EOF
SRC_PKG:unknown
BIN_PKG:$pkg_name
INSTALL:FAIL:$reason
COMMAND:SKIP:安装失败
SERVICE:SKIP:安装失败
REMOVE:SKIP:安装失败
EOF
    msg "安装失败: $reason"
    exit 0
fi


# ================================================================
# 步骤 2: 命令测试
# ================================================================
msg "2. 命令测试 $pkg_name"

if [ -n "$DESKTOP_WHITE" ] && [ -f "$DESKTOP_WHITE" ] && grep -qxF "$pkg_short" "$DESKTOP_WHITE" 2>/dev/null; then
    echo "COMMAND:SKIP:桌面白名单" >> "$result_file"
    msg "跳过命令测试（桌面白名单）: $pkg_short"
else
    # 提取 /usr/bin 与 /usr/sbin 下文件（排除 .so 与 nde-，对齐 ts_common.sh）
    rpm -ql "$pkg_name" 2>/dev/null | grep -E "^(/usr)?/bin/|^(/usr)?/sbin/" | grep -vE "\.so(\.|$)|^/usr/bin/nde-" > "$log_dir/file.list" 2>/dev/null || true

    if [ ! -s "$log_dir/file.list" ]; then
        echo "COMMAND:SKIP:包内无 bin/sbin 文件" >> "$result_file"
        msg "跳过命令测试（无 bin/sbin 文件）"
    else
        # 筛选 ELF 可执行文件
        xargs -r file < "$log_dir/file.list" > "$log_dir/file.type" 2>/dev/null || true
        grep "ELF " "$log_dir/file.type" | awk -F: '{print $1}' > "$log_dir/elf.list" 2>/dev/null || true
        while IFS= read -r cmd; do
            if [ -n "$cmd" ] && [ -x "$cmd" ]; then
                echo "$cmd"
            fi
        done < "$log_dir/elf.list" > "$log_dir/cmd.list"

        if [ ! -s "$log_dir/cmd.list" ]; then
            echo "COMMAND:SKIP:无 ELF 可执行文件" >> "$result_file"
            msg "跳过命令测试（无 ELF 可执行文件）"
        else
            cmd_total=$(wc -l < "$log_dir/cmd.list")
            cmd_fail=0
            : > "$log_dir/cmd_fail.list"

            # 判定策略统一收敛到 ts_cmd_check.sh::ts_cmd_check_one（偏差A）
            while IFS= read -r test_cmd; do
                [ -z "$test_cmd" ] && continue
                safe_name=$(echo "$test_cmd" | tr '/' '_')
                if ts_cmd_check_one "$test_cmd" "$log_dir" "$safe_name"; then
                    :
                else
                    cmd_fail=$((cmd_fail + 1))
                    # 记录 "命令|原因"，供宿主机汇总按命令逐条输出失败明细(偏差B)
                    echo "${test_cmd}|${TS_CMD_REASON}" >> "$log_dir/cmd_fail.list"
                fi
            done < "$log_dir/cmd.list"

            if [ "$cmd_fail" -eq 0 ]; then
                echo "COMMAND:PASS" >> "$result_file"
                msg "命令测试全部通过 ($cmd_total 个)"
            else
                fail_detail=$(awk '{printf "%s%s", (NR>1?";;":""), $0}' "$log_dir/cmd_fail.list" 2>/dev/null || true)
                echo "COMMAND:FAIL:$cmd_fail/$cmd_total 失败: $fail_detail" >> "$result_file"
                msg "命令测试失败: $cmd_fail/$cmd_total"
            fi
        fi
    fi
fi


# ================================================================
# 步骤 3: 服务测试
# ================================================================
msg "3. 服务测试 $pkg_name"

if [ -n "$SERVICE_WHITE" ] && [ -f "$SERVICE_WHITE" ] && grep -qxF "$pkg_short" "$SERVICE_WHITE" 2>/dev/null; then
    echo "SERVICE:SKIP:需特殊配置" >> "$result_file"
    msg "跳过服务测试（需特殊配置）: $pkg_short"
else
    # 仅识别系统级 systemd unit 目录下的 unit 文件，排除文档示例或 user unit，并按 basename 去重
    rpm -ql "$pkg_name" 2>/dev/null \
        | grep -E '^(/usr)?/lib/systemd/system/.*\.(service|socket|target)$|^/etc/systemd/system/.*\.(service|socket|target)$' \
        | awk -F/ '{print $NF}' | sort -u > "$log_dir/unit.list" 2>/dev/null || true
    svc_count=$(wc -l < "$log_dir/unit.list" 2>/dev/null || echo 0)

    if [ "$svc_count" -eq 0 ]; then
        echo "SERVICE:SKIP:包内无systemd unit" >> "$result_file"
        msg "包内无 systemd unit 文件"
    elif [ "$DO_SERVICE_TEST" != "yes" ]; then
        echo "SERVICE:SKIP:未启用服务测试(用--service-test开启)" >> "$result_file"
        msg "跳过服务测试（未启用，检测到 $svc_count 个 unit）"
    elif ! [ -d /run/systemd/system ]; then
        echo "SERVICE:SKIP:容器无systemd运行" >> "$result_file"
        msg "跳过服务测试（容器无 systemd 运行，检测到 $svc_count 个 unit）"
    else
        # 真实校验每个 unit 的 start → is-active → stop
        svc_fail=0
        svc_tested=0
        svc_tpl_skip=0
        svc_detail=""
        : > "$log_dir/service.log"
        while IFS= read -r unit_name; do
            [ -z "$unit_name" ] && continue
            # 模板单元(如 getty@.service)需指定实例名才能启动，直接 start 必失败；跳过并记 SKIP
            case "$unit_name" in
                *@.*)
                    svc_tpl_skip=$((svc_tpl_skip + 1))
                    svc_detail="${svc_detail}${unit_name}:SKIP(模板) "
                    msg "跳过模板单元: $unit_name"
                    continue
                    ;;
            esac
            svc_tested=$((svc_tested + 1))
            msg "测试服务: $unit_name"

            if timeout -s SIGKILL 30 systemctl --no-pager start "$unit_name" >> "$log_dir/service.log" 2>&1 && \
               systemctl is-active "$unit_name" --quiet 2>> "$log_dir/service.log" && \
               { timeout -s SIGKILL 30 systemctl --no-pager stop "$unit_name" >> "$log_dir/service.log" 2>&1 || \
                 grep -iqw "it is configured to refuse manual start/stop" "$log_dir/service.log" 2>/dev/null; }; then
                svc_detail="${svc_detail}${unit_name}:PASS "
            else
                {
                    echo "=== FAIL status for $unit_name ==="
                    systemctl --no-pager status "$unit_name" 2>&1 || true
                } >> "$log_dir/service.log"
                svc_detail="${svc_detail}${unit_name}:FAIL "
                svc_fail=$((svc_fail + 1))
                timeout -s SIGKILL 10 systemctl --no-pager stop "$unit_name" >/dev/null 2>&1 || true
            fi
        done < "$log_dir/unit.list"

        if [ "$svc_fail" -gt 0 ]; then
            echo "SERVICE:FAIL:$svc_fail/$svc_count 失败: $svc_detail" >> "$result_file"
            msg "服务测试失败: $svc_detail"
        elif [ "$svc_tested" -eq 0 ] && [ "$svc_tpl_skip" -gt 0 ]; then
            echo "SERVICE:SKIP:全部为模板单元(需实例名)" >> "$result_file"
            msg "服务测试跳过(全部模板单元): $svc_detail"
        else
            echo "SERVICE:PASS" >> "$result_file"
            msg "服务测试通过: $svc_detail"
        fi
    fi
fi


# ================================================================
# 步骤 4: 卸载
# ================================================================
msg "4. 卸载 $pkg_name"

if yum remove -y --setopt=clean_requirements_on_remove=False "$pkg_name" > "$log_dir/remove.log" 2>&1; then
    if grep -q "scriptlet failed" "$log_dir/remove.log" 2>/dev/null; then
        echo "REMOVE:FAIL:scriptlet failed" >> "$result_file"
        msg "卸载失败: scriptlet failed"
    else
        echo "REMOVE:PASS" >> "$result_file"
        msg "卸载成功"
    fi
else
    if grep -iqw "protected packages" "$log_dir/remove.log" 2>/dev/null; then
        echo "REMOVE:PASS" >> "$result_file"
        msg "卸载跳过（受保护的系统包）"
    else
        echo "REMOVE:FAIL:yum remove 返回非0" >> "$result_file"
        msg "卸载失败"
    fi
fi

msg "=== $pkg_name 测试完成 ==="
