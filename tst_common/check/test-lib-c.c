/* ****************************************************************************
 * @用例ID: 20241205-095422-436186752
 * @用例名称: test-lib-c
 * @用例级别: 3
 * @用例标签:
 * @扩展属性:
 * @用例类型: 功能测试
 * @自动化: 1
 * @超时时间: 0
 * @用例描述: 测试公共C函数
 * ***************************************************************************/

#include "main.h"

char* g_tmpfile = "./test-lib-c.tmpfile";

int tc_setup(int argc, char** argv) {
    msg("this is tc_setup");

    return 0;
}

int do_test(int argc, char** argv) {
    msg("this is do_test");

    ssize_t ret               = 0;
    char    buffer[PAGE_SIZE] = {0};
    char**  output            = NULL;
    char*   test_str          = "test_lib_c";
    ssize_t test_len          = strlen(test_str);
    msg("test str = %s", test_str);

    msg("tmpfile = %s", g_tmpfile);

    assert_true(write_file(g_tmpfile, "%s", test_str) == test_len);
    assert_true(is_exist(g_tmpfile));
    assert_true(is_file(g_tmpfile));
    assert_false(is_dir(g_tmpfile));

    assert_true(cat_file(NULL, g_tmpfile) == test_len);
    assert_true(cat_file(stdout, g_tmpfile) == test_len);
    assert_true(cat_file(stderr, g_tmpfile) == test_len);
    ret = read_file(g_tmpfile, buffer, sizeof(buffer));
    assert_true(ret == test_len);
    assert_true(strcmp(test_str, buffer) == 0);

    output = read_lines_alloc(0, g_tmpfile);
    assert_true(output != NULL);
    assert_true(output[0] != NULL);
    assert_true(strcmp(test_str, output[0]) == 0);
    assert_true(print_string_array(NULL, output, 0, 0) == 1);
    assert_true(print_string_array(stdout, output, 0, 0) == 1);
    assert_true(print_string_array(stderr, output, 0, 0) == 1);
    assert_true(print_string_array(NULL, output, 0, 1) == 1);
    assert_true(print_string_array(stdout, output, 0, 1) == 1);
    assert_true(print_string_array(stderr, output, 0, 1) == 1);
    free_pointer_array((void**)output, 0);
    output = NULL;

    assert_true(append_file(g_tmpfile, "%s", test_str) == test_len);
    test_str = "test_lib_ctest_lib_c";
    test_len = strlen(test_str);
    assert_true(cat_file(NULL, g_tmpfile) == test_len);
    assert_true(cat_file(stdout, g_tmpfile) == test_len);
    assert_true(cat_file(stderr, g_tmpfile) == test_len);
    ret = read_file(g_tmpfile, buffer, sizeof(buffer));
    assert_true(ret == test_len);
    assert_true(strcmp(test_str, buffer) == 0);
    output = read_lines_alloc(0, g_tmpfile);
    assert_true(output != NULL);
    assert_true(output[0] != NULL);
    assert_true(strcmp(test_str, output[0]) == 0);
    assert_true(print_string_array(NULL, output, 0, 0) == 1);
    assert_true(print_string_array(stdout, output, 0, 0) == 1);
    assert_true(print_string_array(stderr, output, 0, 0) == 1);
    assert_true(print_string_array(NULL, output, 0, 1) == 1);
    assert_true(print_string_array(stdout, output, 0, 1) == 1);
    assert_true(print_string_array(stderr, output, 0, 1) == 1);
    free_pointer_array((void**)output, 0);
    output = NULL;

    return 0;
}

int tc_teardown(int argc, char** argv) {
    msg("this is tc_teardown");
    if (is_exist(g_tmpfile)) {
        unlink(g_tmpfile);
    }
    return 0;
}
