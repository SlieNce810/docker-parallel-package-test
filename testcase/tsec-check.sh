#!/bin/bash
# Time: 2025-02-13 17:23:38
# Desc: 开源组件申报检查
#   TencentOS使用的开源软件包都必须在公司安全部门申报，审批通过后才能使用
# 检查过程如下：
# 1、先获取到本次测试的输入文件：本次变更的changelog
# 2、每行读取changelog得到要检查的二进制包名
# 3、通过yum info获取到二进制包对应的源码包
# 4、从源码包名字中提取出name和version，调用tsec的接口检查申报状态信息
# 接口：http://kunlun.cpsc.woa.com/component_declaration/query
# 5、申报通过则本软件包检查通过，否则记录失败
# 6、所有软件包检查通过，流水线成功

# 获取源码包名字（短包名）
get_source_name() {
    src_pkg="$1"
    nv=$(rpm -qp --qf '%{NAME}-%{VERSION}\n' "$src_pkg")
    echo ${nv%-*}
}

# 获取源码包版本
get_source_version() {
    src_pkg="$1"
    nv=$(rpm -qp --qf '%{NAME}-%{VERSION}\n' "$src_pkg")
    echo ${nv##*-}
}

# 获取token
get_token() {
    curl -X POST "http://$1/token" -H  "Accept: application/json" -H  "Content-Type: application/x-www-form-urlencoded" -d "username=$2&amp;password=$3"
}

# 调用接口查询申报状态信息
# 超时策略: --connect-timeout 3 (连接 3s) + --max-time 5 (整体 5s, 超时退出码 28)
get_tsec_check_status() {
    curl --connect-timeout 3 --max-time 5 -sS \
        -X POST "http://$1/component_declaration/query" -d '{
    "solution_name": "TencentOS Server-开源组件扫描", 
    "solution_version": "TS4", 
    "component_name": "'"$2"'",
    "component_version": "'"$3"'",
    "page": 1,
    "page_size": 100}' \
    -H "Accept: application/json" \
    -H "Authorization: Bearer $4"
}

main() {
    g_tmpdir="$(mktemp -d)"
    echo "g_tmpdir=$g_tmpdir"
    user="pipeline"
    passwd="ff43Df3_L23Kxs8"
    API_SERVER="kunlun.cpsc.woa.com"
    update_list="$1"
    fail_num=0
    line=$(cat $update_list | wc -l)
    for i in $(seq $line); do
        bin_pkg=$(sed -n ${i}p $update_list)
        echo "$i / $line : $bin_pkg check"
        src_pkg=$(dnf download --source "$bin_pkg" |tail -n 1 |awk '{print $1}')
        if echo $src_pkg | grep -q "[SKIPPED]"; then
            continue
        fi
        src_name=$(get_source_name "$src_pkg")
        src_version=$(get_source_version "$src_pkg")
        token_all=$(get_token "$API_SERVER" "$user" "$passwd")
        token=$(echo "$token_all" | jq -r '.access_token')
        echo "src_name=$src_name, src_version=$src_version, token=$token"
        get_tsec_check_status "$API_SERVER" "$src_name" "$src_version" "$token" > "$g_tmpdir/$src_name.check"
        if ! grep -q "\"total_count\":1" "$g_tmpdir/$src_name.check"; then
            echo "$bin_pkg source pkg is $src_name, tsec check fail"
            echo " "
            echo "***********cat $g_tmpdir/$src_name.check ************"
            cat "$g_tmpdir/$src_name.check"
            fail_num=$(( fail_num + 1 ))
        else
            echo "$bin_pkg source pkg is $src_name, tsec check success"
        fi
    done
    echo "fail_num=$fail_num"
    if [ $fail_num -eq 0 ]; then
        exit 0
    else
        exit 1
    fi
}

main "$@"