#!/bin/bash
# 构建 Docker 测试基础镜像（拉取 + build）
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_ROOT" || exit 1

base="${DOCKER_BASE_IMAGE:-opencloudos/opencloudos9-minimal}"
target="${DOCKER_TEST_IMAGE:-ocs-pkg-test:latest}"

# 本地没有就拉取
if ! docker image inspect "$base" >/dev/null 2>&1; then
    echo "拉取基础镜像: $base"
    docker pull "$base" || { echo "pull 失败"; exit 1; }
fi

echo "构建测试镜像 $target (基于 $base) ..."
sed "s|{{BASE_IMAGE}}|$base|" "$PROJECT_ROOT/tst_lib/Dockerfile.template" | docker build -t "$target" -

echo "构建完成 exit=$?"
docker images "$target"
