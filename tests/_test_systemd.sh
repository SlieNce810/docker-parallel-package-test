#!/bin/bash
# 测试容器内 systemd 是否可用（决定任务4服务测试方案）
echo "=== 测试容器内 systemd 可行性 ==="

# --privileged + cgroup 挂载 + cgroupns=host 是容器跑 systemd 的常用方案
# 容器内后台启动 init，等待 5 秒让 systemd 就绪，再查询状态
docker run --rm --privileged \
    -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
    --cgroupns=host \
    ocs-pkg-test:latest \
    bash -c "/sbin/init & sleep 5; echo '--- is-system-running ---'; systemctl is-system-running 2>&1; echo '--- list-units ---'; systemctl list-units --type=service --no-pager 2>&1 | head -8"

echo ""
echo "exit=$?"
