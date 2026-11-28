#!/bin/bash
# 验证特权容器 detached --entrypoint /sbin/init 让 systemd 作为 PID 1 引导
set -e

cname="ocs_systemd_probe_$$"
trap 'docker rm -f "$cname" >/dev/null 2>&1 || true' EXIT

echo "=== 测试容器内 systemd (detached PID 1 + docker exec) ==="
docker run -d --privileged --cgroupns=host \
    -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
    --name "$cname" --entrypoint /sbin/init \
    "${DOCKER_TEST_IMAGE:-ocs-pkg-test:latest}" >/dev/null

st="unknown"
for _ in $(seq 1 20); do
    st=$(docker exec "$cname" systemctl is-system-running 2>/dev/null || true)
    case "$st" in
        running|degraded) break ;;
        *) sleep 1 ;;
    esac
done

echo "systemd status: $st"
docker exec "$cname" systemctl list-units --type=service --no-pager 2>&1 | head -n 10

case "$st" in
    running|degraded) echo "PASS: 容器内 systemd 引导成功 ($st)" ;;
    *) echo "FAIL: systemd 状态异常 ($st)"; exit 1 ;;
esac
