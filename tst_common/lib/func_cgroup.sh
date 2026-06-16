#!/bin/bash
# Time: 2024-12-17 12:12:40
# Desc: 对cgroup的常用操作进行封装

# Func: 获取cgroup指定子系统的挂载点
# Args:
#   $1 -- 要获取的cgroup子系统，如果是cgroup v2则此参数会被忽略
get_cgroup_mount_point() {
    local subsystem="${1}"
    while read -r _ mp fs op _; do
        if [ "${fs}" == cgroup2 ]; then
            echo "${mp}"
            return 0
        elif [ "${fs}" == cgroup ]; then
            if [ -z "${subsystem}" ]; then
                msg "cgroup v1 need a subsystem"
                return 1
            fi
            if echo "${op}" | grep -wq "${subsystem}"; then
                echo "${mp}"
                return 0
            fi
        else
            continue
        fi
    done </proc/mounts
    msg "cgroup with subsystem ${subsystem} mount point not found"
    return 1
}

# Func: 强制删除一个cgroup组及其子组，如果组内有进程则将进程进行相应处理
# Args:
#   $1 -- 组内进程处理方式：kill/parent
#   $2 -- cgroup组路径
rm_cgroup_force() {
    local ret=0
    local task_handle="${1}"
    local cg_dir
    cg_dir="$(realpath "${2}")"
    if [ ! -d "${cg_dir}" ]; then
        msg "cgroup ${cg_dir} not exist"
        return 1
    fi
    if [ ! -f "${cg_dir}/../tasks" ]; then
        msg "cgroup ${cg_dir} may root, can not remove"
        return 1
    fi
    # shellcheck disable=SC2044
    for t in $(find "${cg_dir}" -name tasks | awk '{print length(), $0}' | sort -n -r | awk '{print $2}'); do
        # shellcheck disable=SC2013
        for p in $(cat "${t}"); do
            case "${task_handle}" in
                kill)
                    if [ "$$" == "${p}" ]; then
                        msg "the self task ${p} may not kill"
                        echo "${p}" >"${cg_dir}/../tasks"
                    else
                        msg "kill -9 ${p}"
                        kill -9 "${p}"
                    fi
                    ;;
                parent)
                    msg "move task ${p} to ${cg_dir}/../tasks"
                    write_file "${cg_dir}/../tasks" "${p}" 2>/dev/null
                    ;;
                *)
                    msg "unknown handler ${task_handle}"
                    return 1
                    ;;
            esac
        done
        t_dir="$(dirname "${t}")"
        if rmdir "${t_dir}"; then
            msg "remove ${t_dir} success"
        else
            msg "remove ${t_dir} fail"
            cat "${t}"
            ret=1
        fi
    done
    return ${ret}
}
# Func: 强制删除一个cgroup组及其子组，如果组内有进程则将进程kill
# Args:
#   $* -- cgroup组路径
rm_cgroup_kill() {
    for g in "$@"; do
        rm_cgroup_force kill "${g}"
    done
}
# Func: 强制删除一个cgroup组及其子组，如果组内有进程则将进程移动到父组
# Args:
#   $* -- cgroup组路径
rm_cgroup_move() {
    for g in "$@"; do
        rm_cgroup_force parent "${g}"
    done
}

is_docker_service_started() {
    docker ps >/dev/null 2>&1
}
# Func: 启动docker服务
docker_service_start() {
    systemctl --no-pager status docker.service && return 0
    which docker || yum install -y docker
    which docker || return 1
    systemctl --no-pager cat docker.service || return 1
    is_docker_service_started || systemctl --no-pager start docker.service
    systemctl --no-pager status docker.service || return 1
    is_docker_service_started || return 1
    return 0
}
# Func: 停止docker服务
docker_service_stop() {
    systemctl --no-pager status docker.service || return 0
    systemctl --no-pager stop docker.service
    systemctl --no-pager status docker.service && return 1
    return 0
}
# Func: 拉取docker镜像
# Args:
#   $1 -- 容器镜像名，常用的镜像如下
# mirrors.tencent.com/tlinux/tlinux2.2
# mirrors.tencent.com/tlinux/tlinux2.4-public
# mirrors.tencent.com/tlinux/tlinux2.6
# mirrors.tencent.com/tlinux/tlinux3.1
# mirrors.tencent.com/tlinux/tlinux3.2
# mirrors.tencent.com/tlinux/tlinux4.0
# mirrors.tencent.com/tencentos/tencentos4-minimal
# mirrors.tencent.com/tencentos/tencentos4-minimal
# mirrors.tencent.com/tencentos/tencentos3-minimal
#
# mirrors.tencent.com/tlinux/tlinux2.4_aarch64
# mirrors.tencent.com/tlinux/tlinux3.1-aarch64
# mirrors.tencent.com/tlinux/tlinux3.2-aarch64
# mirrors.tencent.com/tlinux/tlinux4.0-aarch64
# mirrors.tencent.com/tencentos/tencentos4-minimal-aarch64
# mirrors.tencent.com/tencentos/tencentos4-minimal-aarch64
# mirrors.tencent.com/tencentos/tencentos3-minimal-aarch64
docker_pull() {
    is_docker_service_started || docker_service_start
    is_docker_service_started || return 1
    docker pull "$1"
}
# Func: 启动docker容器
# Args:
#   $* -- docker run的参数
docker_run() {
    is_docker_service_started || docker_service_start
    is_docker_service_started || return 1
    docker run "$@"
}
