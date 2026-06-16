#!/usr/bin/env python3
# coding: utf-8
# Time: 2023-04-20 14:29:37
"""
解析项目中的测试套和用例信息，支持多种导出格式
用法：./extract_case.py
"""

import os
import subprocess

if __name__ == "__main__":
    subprocess.run(
        ["./tsuite", "export"], cwd=os.path.dirname(os.path.abspath(__file__))
    )
