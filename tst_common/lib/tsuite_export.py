#!/usr/bin/env python3
# coding: utf-8
# Time: 2024-08-28 20:55:07
# Desc: 对测试套的用例格式等进行检查并导出用例

import json
import os
import re
import subprocess
import sys
from typing import List

g_error_count = 0


def error(testsuite, testcase, *args, **kwargs):
    global g_error_count
    g_error_count += 1
    print("ERROR", testsuite, testcase, *args, **kwargs)

def warning(testsuite, testcase, *args, **kwargs):
    print("WARNING", testsuite, testcase, *args, **kwargs)


def is_testcase(file_path) -> bool:
    if not os.path.isfile(file_path):
        return False
    # 文件后缀名不符合,直接返回False
    if not (file_path.endswith(".c") or file_path.endswith(".sh") or file_path.endswith(".py")):
        return False
    line_count = 0
    try:
        with open(file_path, "r", encoding="utf-8") as f:
            for line in f.readlines():
                line_count += 1
                if "@用例ID:" in line:
                    return True
                # 有的文件可能很大,有很多行,关键字[@用例ID:]一般会出现在文件头部,因此限制一下读的文件行数
                if line_count > 100:
                    return False
    except:  # noqa: E722
        return False
    return False


def is_testsuite(dir_path) -> bool:
    if not os.path.isdir(dir_path):
        return False
    if not os.path.exists(os.path.join(dir_path, "tsuite")):
        return False
    if not os.path.isdir(os.path.join(dir_path, "testcase")):
        return False
    if os.path.isdir(os.path.join(os.path.dirname(dir_path), "tst_common")):
        return False
    return True


# 在Python中执行shell命令
class Command:
    def __init__(self, command, cwd=None, timeout=None, fail_exception: bool = False):
        self.command = command
        self.cwd = cwd
        self.timeout = timeout
        self.fail_exception = fail_exception
        self.output_stdout = None
        self.output_stderr = None
        self.proc = None
        self.pid = 0
        self.return_code = 0

    def run(self, stdout=None, stderr=None):
        run_stdout = sys.stdout if stdout is None else stdout
        run_stderr = sys.stderr if stderr is None else stderr
        self.proc = subprocess.Popen(
            self.command,
            shell=True,
            encoding="utf-8",
            cwd=self.cwd,
            stdout=run_stdout,
            stderr=run_stderr,
        )
        self.proc.communicate(timeout=self.timeout)
        self.pid = self.proc.pid
        self.return_code = self.proc.returncode
        run_stdout.flush()
        run_stderr.flush()
        if self.return_code != 0 and self.fail_exception:
            raise Exception(f"command {self.command} fail {self.return_code}")
        return self.proc.returncode

    def run_quiet(self):
        self.proc = subprocess.Popen(
            self.command,
            shell=True,
            encoding="utf-8",
            cwd=self.cwd,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        (self.output_stdout, self.output_stderr) = self.proc.communicate(timeout=self.timeout)
        self.pid = self.proc.pid
        self.return_code = self.proc.returncode
        if self.return_code != 0 and self.fail_exception:
            raise Exception(f"command {self.command} fail {self.return_code}")
        return self.proc.returncode


class TestCase:
    """
    测试用例初始化传入一个用例文件,通过解析用例文件内容实例化用例
    """

    # 普通用例属性,一个用例只有一个,文件中第一个属性生效
    COMMON_ATTR = (
        "用例ID",
        "责任人",
        "用例名称",
        "用例级别",
        "用例类型",
        "自动化",
        "超时时间",
    )
    # 可以有多个的用例属性
    MULTI_ATTR = ("用例标签", "扩展属性", "用例描述", "预置条件")
    # 用例ID唯一
    TESTCASE_ID = dict()

    def __init__(self, testsuite, testcase_file):
        self.attr_text = list()
        self.testsuite = testsuite
        self.testsuite_path = self.testsuite.testsuite_path
        self.testsuite_name = os.path.basename(self.testsuite_path)
        self.testcase_file = testcase_file
        # 用例属性中None表示没有默认值,必须要能从用例文件中提取到,其他使用默认值
        self.default_attr = self.testsuite.global_attr
        self.testcase_attr = {
            "测试套": self.testsuite_name,
            "用例文件": None,
            "用例ID": None,
            "责任人": self.default_attr.get("责任人", ""),
            "用例名称": None,
            "用例级别": self.default_attr.get("用例级别", "3"),
            "用例标签": self.default_attr.get("用例标签", ""),
            "扩展属性": self.default_attr.get("扩展属性", ""),
            "用例类型": self.default_attr.get("用例类型", "功能测试"),
            "自动化": self.default_attr.get("自动化", "1"),
            "超时时间": self.default_attr.get("超时时间", "0"),
            "用例描述": "",
            "预置条件": "",
            "测试步骤": "",
            "预期结果": "",
            "执行命令": "",
        }
        self.parse()

    @classmethod
    def check_id_unique(cls, testcase_id, testsuite_name, testcase_file):
        if testcase_id in cls.TESTCASE_ID:
            if testsuite_name == cls.TESTCASE_ID[testcase_id][0] and testcase_file == cls.TESTCASE_ID[testcase_id][1]:
                return True
            error(
                testsuite_name,
                testcase_file,
                f"用例ID {testcase_id} 重复: {testsuite_name} {testcase_file} 和 "
                f"{cls.TESTCASE_ID[testcase_id][0]} {cls.TESTCASE_ID[testcase_id][1]}",
            )
            return False
        cls.TESTCASE_ID[testcase_id] = (testsuite_name, testcase_file)
        return True

    def check(self):
        """
        检查用例属性是否满足基本格式要求
        :return: 用例属性检查的错误个数,0表示用例属性格式无错误
        """
        value = self.testcase_attr.get("用例ID")
        if value is None or re.match(r"\d{8}-\d{6}-\d{9}", value) is None:
            warning(
                self.testsuite_name,
                self.testcase_attr.get("用例文件"),
                f"用例ID {value} 格式错误,正确格式为: 20220418-230037-838974137。"
                f"推荐使用命令生成用例,其中用例ID自动生成: ./tsuite new case [sh|c|py] case_name",
            )

        value = self.testcase_attr.get("用例名称")
        if value is None or len(value) == 0:
            error(
                self.testsuite_name,
                self.testcase_attr.get("用例文件"),
                "用例名称不能为空",
            )

        value = self.testcase_attr.get("用例级别")
        if value is None or re.match(r"\d", value) is None or int(value) > 5 or int(value) < 0:
            error(
                self.testsuite_name,
                self.testcase_attr.get("用例文件"),
                "用例级别必须为数字,且取值范围为[0-5]",
            )

        value = self.testcase_attr.get("用例类型")
        valid_type = (
            "功能测试",
            "性能测试",
            "安全测试",
            "可靠性测试",
            "稳定性测试",
            "兼容性测试",
            "界面体验测试",
            "其他",
        )

        if value is None or len(value) == 0 or value not in valid_type:
            error(
                self.testsuite_name,
                self.testcase_attr.get("用例文件"),
                f"用例类型有效取值范围是: {','.join(valid_type)}",
            )

        value = self.testcase_attr.get("自动化")
        if value is None or len(value) == 0 or re.match(r"\d", value) is None or int(value) not in (0, 1):
            error(
                self.testsuite_name,
                self.testcase_attr.get("用例文件"),
                "自动化取值为0表示本用例为手动用例,1表示为自动化用例,其他值无效",
            )

        value = self.testcase_attr.get("超时时间")
        if value is None or len(value) == 0 or re.match(r"\d+", value) is None or int(value) < 0:
            error(
                self.testsuite_name,
                self.testcase_attr.get("用例文件"),
                "超时时间应为大于等于0的整数,单位为秒,0表示用例不设置超时时间",
            )

        value = self.testcase_attr.get("测试步骤")
        if value is None or len(value) == 0:
            error(
                self.testsuite_name,
                self.testcase_attr.get("用例文件"),
                "用例测试步骤不能为空",
            )

        value = self.testcase_attr.get("预期结果")
        if value is None or len(value) == 0:
            error(
                self.testsuite_name,
                self.testcase_attr.get("用例文件"),
                "用例预期结果不能为空",
            )

    def _read_testcase_attrs(self):
        with open(self.testcase_file, encoding="utf-8") as f:
            for line in f.readlines():
                if re.search(r"@.*:", line):
                    self.attr_text.append(line)

    def _get_attr_common(self, attr: str) -> str:
        """
        获取指定属性的值
        :param attr: 需要获取的属性
        :return: 无有效值则返回None
        """
        for line in self.attr_text:
            if f"@{attr}:" not in line:
                continue
            return re.sub(f".*@{attr}:", "", line).strip()

    def _get_attr_multi(self, attr: str) -> str:
        """
        获取属性的值,如果值有多个则组成tuple返回,值为空会被忽略
        :param attr:
        :return: 无有效值则返回None
        """
        attr_list = list()
        for line in self.attr_text:
            if f"@{attr}:" not in line:
                continue
            value = re.sub(f".*@{attr}:", "", line).strip()
            if value:
                attr_list.append(value)
        return "\n".join(attr_list) if attr_list else None

    def _get_step_expect(self):
        step = list()
        step_count = 0
        expect = list()
        # 检查测试步骤和预期结果是否匹配
        # 0 -- 表示初始状态
        # 1 -- 表示已经有测试步骤了
        # 2 -- 表示已经有预期结果了
        flag = 0
        for line in self.attr_text:
            if "@测试步骤:" in line:
                step_count += 1
                step_value = re.sub(".*@测试步骤:([0-9]:)*", "", line).strip()
                if len(step_value) == 0:
                    error(
                        self.testsuite_name,
                        self.testcase_attr.get("用例文件"),
                        f"用例文件中第 {step_count} 个测试步骤内容为空",
                    )
                step.append(f"步骤{step_count}: {step_value}")
                flag = 1
            if "@预期结果:" in line:
                if flag == 0:
                    raise ValueError(f"{self.testcase_file}: 预期结果前没有测试步骤: {line}")
                elif flag == 1:
                    expect_value = re.sub(".*@预期结果:([0-9]:)*", "", line).strip()
                    if len(expect_value) == 0:
                        error(
                            self.testsuite_name,
                            self.testcase_attr.get("用例文件"),
                            f"用例文件中第 中第 {step_count} 步的预期结果内容为空",
                        )
                    expect.append(f"步骤{step_count}预期: {expect_value}")
                    flag = 2
                elif flag == 2:
                    expect_value = re.sub(".*@预期结果:([0-9]:)*", "", line).strip()
                    # 将两个预期合并起来
                    if len(expect_value) > 0:
                        expect.append(f"; {expect_value}")
        return "\n".join(step), "\n".join(expect)

    def parse(self):
        """
        从用例文件里面解析用例属性信息
        :return:
        """
        if not os.path.isfile(self.testcase_file):
            raise FileNotFoundError(f"testcase file {self.testcase_file} not found")
        if not is_testcase(self.testcase_file):
            raise TypeError(f"file {self.testcase_file} not testcase")
        self._read_testcase_attrs()
        self.testcase_attr["用例文件"] = (
            os.path.realpath(self.testcase_file).replace(os.path.realpath(self.testsuite_path), "", 1).lstrip("/")
        )
        self.testcase_attr["执行命令"] = f"{self.testsuite.tsuite_relative_path} run {self.testcase_attr['用例文件']}"
        for attr in TestCase.COMMON_ATTR:
            value = self._get_attr_common(attr)
            if value:
                self.testcase_attr[attr] = value
        for attr in TestCase.MULTI_ATTR:
            value = self._get_attr_multi(attr)
            if value:
                self.testcase_attr[attr] = value
        step, expect = self._get_step_expect()
        self.testcase_attr["测试步骤"] = step
        self.testcase_attr["预期结果"] = expect
        self.check()

    def get_extern_attr(self, key: str) -> str:
        """
        从扩展属性中提取指定关键字的值
        :param key: 扩展属性中的关键字
        :return: 如果没找到则返回None
        """
        if f"{key}=" not in self.testcase_attr["扩展属性"]:
            return ""
        regex = re.compile(rf"{key}='(?P<signal_quotes>.*?)'")
        match = regex.match(self.testcase_attr["扩展属性"])
        if match:
            return match.groupdict()["signal_quotes"].strip()
        regex = re.compile(rf'{key}="(?P<double_quotes>.*?)"')
        match = regex.match(self.testcase_attr["扩展属性"])
        if match:
            return match.groupdict()["double_quotes"].strip()
        regex = re.compile(rf"{key}=(?P<no_quotes>.*?)\s")
        match = regex.match(self.testcase_attr["扩展属性"])
        if match:
            return match.groupdict()["no_quotes"].strip()

    def get_attr(self, attr: str):
        return self.testcase_attr.get(attr, "")


class TestSuite:
    """
    测试套初始化传入测试套所在的目录,通过解析测试套内的信息进行实例化
    """

    def __init__(self, testsuite_path):
        self.testsuite_name = None
        self.testsuite_path = os.path.realpath(testsuite_path)
        self.testcases: List[TestCase] = list()
        self.global_attr = {
            "责任人": "",
            "用例级别": "3",
            "用例标签": "",
            "扩展属性": "",
            "用例类型": "功能测试",
            "自动化": "1",
            "超时时间": "0",
        }
        cmd = Command(
            f"cd {self.testsuite_path} && git ls-remote --get-url origin",
            fail_exception=True,
        )
        cmd.run_quiet()
        self.git_url = cmd.output_stdout.strip()
        cmd = Command("git rev-parse --show-toplevel", fail_exception=True)
        cmd.run_quiet()
        self.project_path = os.path.realpath(cmd.output_stdout.strip())
        self.project_name = re.sub(r"\.git$", "", re.sub(r".*/", "", self.git_url))
        self.tsuite_relative_path = os.path.join(
            f"./{self.project_name}",
            re.sub(self.project_path, "", self.testsuite_path),
            "tsuite",
        )
        self.parse()

    def check(self):
        testcase_names = dict()
        for testcase in self.testcases:
            case_path = testcase.get_attr("用例文件")
            testcase_name = str(os.path.join(testcase.testsuite_name, case_path).replace("/", "_"))
            new_testcase_name = ".".join(testcase_name.split(".")[:-1])
            if new_testcase_name in testcase_names:
                error(
                    self.testsuite_name,
                    testcase.get_attr("用例文件"),
                    f"用例名称 {new_testcase_name} 重复: {testcase.get_attr('用例文件')} 和 "
                    f"{testcase_names[testcase_name]}",
                )
            else:
                testcase_names[testcase_name] = testcase.get_attr("用例文件")

    def parse_global_attr(self):
        readme = None
        for f in os.listdir(self.testsuite_path):
            if re.match(r"readme\.md", f, re.IGNORECASE):
                readme = os.path.join(self.testsuite_path, f)
                break
        if readme is None:
            return
        with open(readme, "r") as f:
            for line in f.readlines():
                line = re.sub(r"^[-\s]*", "", line)
                line = re.sub(r"\s*<br>\s*$", "", line)
                line = re.sub(r"\s*</p>\s*$", "", line)
                line = line.strip()
                for a in self.global_attr:
                    p = f"@{a}:"
                    if not line.startswith(p):
                        continue
                    self.global_attr[a] = re.sub(p, "", line).strip()
                    break
        if not self.global_attr["用例级别"]:
            self.global_attr["用例级别"] = "3"
        if not self.global_attr["用例类型"]:
            self.global_attr["用例类型"] = "功能测试"
        if not self.global_attr["自动化"]:
            self.global_attr["自动化"] = "1"
        if not self.global_attr["超时时间"]:
            self.global_attr["超时时间"] = "0"

    def parse(self):
        if not os.path.isdir(self.testsuite_path):
            raise NotADirectoryError(f"testsuite path {self.testsuite_path} not dir")
        if not is_testsuite(self.testsuite_path):
            raise TypeError(f"path {self.testsuite_path} not testsuite")
        self.testsuite_name = os.path.basename(self.testsuite_path)
        self.parse_global_attr()
        # 遍历测试套下的testcase目录
        for now_path, dirs, files in os.walk(os.path.join(self.testsuite_path, "testcase")):
            for file_name in files:
                file_path = os.path.join(now_path, file_name)
                if not is_testcase(file_path):
                    continue
                self.testcases.append(TestCase(self, file_path))
        self.check()

    def case_extract(self, testcase):
        suite_cases = list()
        tcase = TCase(testcase)
        testcase_path = os.path.join(".", "testcase", testcase.testcase_file)

        case_path = testcase.get_attr("用例文件")
        testcase_name = os.path.join(testcase.testsuite_name, case_path).replace("/", "_")
        tcase.testcase_info["name"] = ".".join(testcase_name.split(".")[:-1])
        tcase.testcase_info["directory"] = testcase.testsuite_name
        tcase.testcase_info["git_path"] = self.git_url

        create_cmd = Command(f"cd {self.testsuite_path} && git log -1 --reverse --format='%an' {testcase_path}")
        create_cmd.run_quiet()
        tcase.testcase_info["create_person"] = create_cmd.output_stdout.rstrip("\n")

        update_cmd = Command(f"cd {self.testsuite_path} && git log -1 --format='%an' {testcase_path}")
        update_cmd.run_quiet()
        tcase.testcase_info["update_person"] = update_cmd.output_stdout.rstrip("\n")

        suite_cases.append(tcase.testcase_info)
        return suite_cases

    def export_tcase(self):
        all_case = list()
        for testcase in self.testcases:
            cases = self.case_extract(testcase)
            if cases:
                all_case += cases

        json_file = os.path.join(self.testsuite_path, "tcase.json")
        if os.path.exists(json_file):
            os.remove(json_file)
        with open(json_file, "w") as f:
            json.dump(all_case, f, indent=4, ensure_ascii=False)
        print(f"testsuite {self.testsuite_name} export complete: {json_file}")

    def export_excel(self):
        from openpyxl import Workbook
        from openpyxl.styles import Alignment

        title = {
            "测试套": 9,
            "用例名称": 9,
            "用例级别": 9,
            "用例描述": 15,
            "预置条件": 20,
            "测试步骤": 30,
            "预期结果": 30,
            "用例类型": 9,
            "自动化": 9,
            "执行命令": 15,
            "用例文件": 9,
            "用例ID": 9,
            "超时时间": 9,
            "责任人": 9,
            "用例标签": 9,
            "扩展属性": 9,
        }
        wb = Workbook()
        ws = wb.active
        ws.title = self.testsuite_name
        ws.append([k for k in title])
        for testcase in self.testcases:
            ws.append([testcase.get_attr(attr) for attr in title])
        # 设置格式
        alignment = Alignment(
            wrap_text=True,  # 自动换行
            vertical="top",  # 垂直上对齐
            horizontal="left",  # 水平左对齐
        )
        is_set_width = True
        for row in ws.rows:
            for cell in row:
                if is_set_width:
                    ws.column_dimensions[cell.column_letter].width = title[cell.value]
                cell.alignment = alignment
            is_set_width = False

        excel_file = os.path.join(self.testsuite_path, f"{self.testsuite_name}.xlsx")
        if os.path.exists(excel_file):
            os.remove(excel_file)
        wb.save(excel_file)
        print(f"testsuite {self.testsuite_name} export complete: {excel_file}")

    def export(self, output_type: str = "tcase"):
        print(f"export output type {output_type}")
        if output_type == "tcase":
            self.export_tcase()
        elif output_type == "excel":
            self.export_excel()
        else:
            error(self.testsuite_name, None, f"unknown export type {output_type}")


class TCase:
    def __init__(self, testcase: TestCase):
        self.testcase_info = {
            "name": "",
            "is_template_case": 0,
            "test_scene": "",
            "test_step": testcase.get_attr("测试步骤"),
            "expect_result": testcase.get_attr("预期结果"),
            "note": "",
            "signs": testcase.get_attr("用例标签"),
            "directory": "",
            "level": int(testcase.get_attr("用例级别")),
            "git_path": "",
            "run_cmd": testcase.get_attr("执行命令"),
            "tapd_url": "",
            "create_person": "",
            "update_person": "",
            "responsible_person": testcase.get_attr("责任人"),
            "timeout": testcase.get_attr("超时时间"),
            "auto": 1 if testcase.get_attr("自动化") == "1" else 0,
            "u_id": testcase.get_attr("用例ID"),
            "series": 0,
            "setup_cmd": "",
            "teardown_cmd": "",
        }


def main():
    tsuite_topdir = os.environ.get("TST_TS_TOPDIR")
    if not tsuite_topdir:
        tsuite_topdir = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    if not is_testsuite(tsuite_topdir):
        tsuite_topdir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if not is_testsuite(tsuite_topdir):
        raise FileNotFoundError("the tsuite export file not in testsuite")
    suite = TestSuite(tsuite_topdir)
    output_type = "tcase"
    if len(sys.argv) >= 2:
        output_type = sys.argv[1]
    suite.export(output_type=output_type)
    if g_error_count == 0:
        exit(0)
    else:
        exit(1)


if __name__ == "__main__":
    main()
