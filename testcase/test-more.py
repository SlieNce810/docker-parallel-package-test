#!/usr/bin/python3
# -*- coding: UTF-8 -*-

import os
import re
import sys
import json
import datetime
import subprocess


def get_pkg_name_by_binary(binary: str):
    return "-".join(binary.split("-")[:-2])


def query_rpm_install_by(binary: str):
    binary_name = get_pkg_name_by_binary(binary)
    dependence_list = []

    cmd = f"rpm-dep -I {binary_name}"
    subprocess.call(cmd, shell=True)

    result_name = f"./dep_tree__{binary_name}__install_by.json"
    if os.path.exists(result_name):
        js = json.loads(open(result_name, "r").read())
        
        for pkg in js['next']:
            dependence_list.append(pkg['pkg_name'])
        # remove json file
        os.remove(result_name)
    return dependence_list


def main(update_info_file, output_file):
    updated_packages = []
    updated_packages_more = []
    
    with open(update_info_file, "r") as f:
        for line in f.readlines():
            updated_packages.append(line.strip())

    for package in set(updated_packages):
        if "-debugsource-" in package or "-debuginfo-" in package:
            continue
        install_by_list = query_rpm_install_by(package)
        print(f"{package} install by: {install_by_list}")
        updated_packages_more.extend(install_by_list)
        updated_packages_more.append(package)

    with open(output_file, "w") as f:
        for package in set(updated_packages_more):
            f.write(package + "\n")


if __name__ == '__main__':
    if len(sys.argv) < 4:
        print(f"Usage: {sys.argv[0]} <os_version> <update_info_file> <output_file>")
        sys.exit(1)

    if sys.argv[1] == "oc9":
        os.system("cp config/oc.conf /etc/rpm-dep/dep-repodata.conf")
    elif sys.argv[1] == "ts4":
        os.system("cp config/ts.conf /etc/rpm-dep/dep-repodata.conf")
    else:
        print(f"Unknown os version: {sys.argv[1]}")
        sys.exit(2)

    try:
        print("Start redis")
        os.system("systemctl enable redis")
        os.system("systemctl start redis")
        print("Start rpm-depd")
        os.system("systemctl enable rpm-depd")
        os.system("systemctl start rpm-depd")
        print("rpm-depd init")
        os.system("rpm-dep --init")
    except Exception as e:
        print(f"Failed to init rpm-dep: {e}")
        sys.exit(3)

    print(f"Init rpm-dep successfully")
    main(sys.argv[2], sys.argv[3])
