#!/bin/bash
# 临时脚本：构建 Docker 测试基础镜像（拉取 + build）
cd /home/mofan/01_openSource/yum-ci-pkg-test || exit 1

# 修复 CRLF，避免 Dockerfile 里出现 ^M
sed -i 's/\r$//' tst_lib/Dockerfile.template

base="opencloudos/opencloudos9-minimal"

# 本地没有就拉取
if ! docker image inspect "$base" >/dev/null 2>&1; then
    echo "拉取基础镜像: $base"
    docker pull "$base" || { echo "pull 失败"; exit 1; }
fi

# 用模板构建带 strace 的测试镜像
echo "构建测试镜像 ocs-pkg-test:latest ..."
sed "s|{{BASE_IMAGE}}|$base|" tst_lib/Dockerfile.template | docker build -t ocs-pkg-test:latest -

echo "构建完成 exit=$?"
docker images ocs-pkg-test:latest
