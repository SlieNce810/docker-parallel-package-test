#ifndef __COMMON_H__
#define __COMMON_H__

#include <assert.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/types.h>
#include <sys/user.h>
#include <unistd.h>

#include "benchmark.h"
#include "common_func.h"

#define TST_PASS 0
#define TST_FAIL 1
#define TST_INIT 2
#define TST_SKIP 3

extern void _skip_test(const char* message, const char* file, int line, const char* func);

#define skip_test(message) _skip_test(message, __FILE__, __LINE__, __FUNCTION__)

#define skip_if_true(expr)                    \
    do {                                      \
        if (expr) {                           \
            skip_test("skip_if_true " #expr); \
        }                                     \
    } while (0)

#define skip_if_false(expr)                    \
    do {                                       \
        if (!(expr)) {                         \
            skip_test("skip_if_false " #expr); \
        }                                      \
    } while (0)

extern void _tc_pass(void);

extern void _tc_fail(void);

extern void _tst_assert(const char* expr, const char* file, int line, const char* func);

// 功能：断言表达式返回真
// 参数：
//   expr -- 表达式
// 返回值：无
#define assert_true(expr)                                         \
    do {                                                          \
        if (expr) {                                               \
            _tc_pass();                                           \
        } else {                                                  \
            _tc_fail();                                           \
            _tst_assert(#expr, __FILE__, __LINE__, __FUNCTION__); \
        }                                                         \
    } while (0)

// 功能：断言表达式返回假
// 参数：
//   expr -- 表达式
// 返回值：无
#define assert_false(expr)                                        \
    do {                                                          \
        if (!(expr)) {                                            \
            _tc_pass();                                           \
        } else {                                                  \
            _tc_fail();                                           \
            _tst_assert(#expr, __FILE__, __LINE__, __FUNCTION__); \
        }                                                         \
    } while (0)

extern void show_tc_control(void);

extern int tc_setup_common(int argc, char** argv) __attribute__((weak));

extern int tc_setup(int argc, char** argv) __attribute__((weak));

extern int do_test(int argc, char** argv) __attribute__((weak));

extern int tc_teardown(int argc, char** argv) __attribute__((weak));

extern int tc_teardown_common(int argc, char** argv) __attribute__((weak));

#endif   // __COMMON_H__
