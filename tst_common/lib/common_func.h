// Time: 2024-12-03 16:06:47
// Desc: C公共函数

#ifndef __COMMON_FUNC_H__

#    include <stddef.h>
#    include <stdio.h>
#    include <sys/syscall.h>
#    include <sys/types.h>

#    ifndef MAX_LOG_LEN
#        define MAX_LOG_LEN 4096
#    endif /* MAX_LOG_LEN */

#    ifndef MAX_CMD_LEN
#        define MAX_CMD_LEN 4096
#    endif /* MAX_CMD_LEN */

#    ifndef PAGE_SHIFT
#        define PAGE_SHIFT 12
#    endif /* PAGE_SHIFT */
#    ifndef PAGE_SIZE
#        define PAGE_SIZE (1UL << PAGE_SHIFT)
#    endif /* PAGE_SIZE */
#    ifndef PAGE_MASK
#        define PAGE_MASK (~(PAGE_SIZE - 1))
#    endif /* PAGE_MASK */

#    define ALIGN_MASK(x, mask) (((x) + (mask)) & ~(mask))
#    define ALIGN(x, a) ALIGN_MASK(x, (__typeof__(x))(a) - 1)
#    define ALIGN_DOWN(x, a) ALIGN((x) - ((a) - 1), (a))
#    define IS_ALIGNED(x, a) (((x) & ((typeof(x))(a) - 1)) == 0)
#    define PAGE_ALIGN(addr) ALIGN(addr, PAGE_SIZE)

#    define KB (1024)
#    define MB (KB * KB)
#    define GB (MB * KB)

#    define ARRAY_SIZE(arr) (sizeof(arr) / sizeof((arr)[0]))

extern int _print(const char* format, ...);

#    define min(a, b) ((a) > (b) ? (b) : (a))
#    define max(a, b) ((a) < (b) ? (b) : (a))
#    ifndef gettid
#        define gettid() syscall(SYS_gettid)
#    endif /* gettid */

#    define dbg(format, ...)                                                              \
        do {                                                                              \
            _print("%s:%d %s: " format, __FILE__, __LINE__, __FUNCTION__, ##__VA_ARGS__); \
        } while (0)
#    define msg(format, ...)                                                              \
        do {                                                                              \
            _print("%s:%d %s: " format, __FILE__, __LINE__, __FUNCTION__, ##__VA_ARGS__); \
        } while (0)
#    define warn(format, ...)                                                             \
        do {                                                                              \
            _print("%s:%d %s: " format, __FILE__, __LINE__, __FUNCTION__, ##__VA_ARGS__); \
        } while (0)
#    define err(format, ...)                                                              \
        do {                                                                              \
            _tc_fail();                                                                   \
            _print("%s:%d %s: " format, __FILE__, __LINE__, __FUNCTION__, ##__VA_ARGS__); \
        } while (0)

#    define perr(format, ...)                                                                 \
        do {                                                                                  \
            if (errno)                                                                        \
                _print("%s:%d %s:%d:%s:" format,                                              \
                       __FILE__,                                                              \
                       __LINE__,                                                              \
                       __FUNCTION__,                                                          \
                       errno,                                                                 \
                       strerror(errno),                                                       \
                       ##__VA_ARGS__);                                                        \
            else                                                                              \
                _print("%s:%d %s: " format, __FILE__, __LINE__, __FUNCTION__, ##__VA_ARGS__); \
        } while (0)

extern int is_file(const char* path, ...);

extern int is_dir(const char* path, ...);

extern int is_exist(const char* path, ...);

extern ssize_t read_line(int line, char* buff, ssize_t size, const char* path_format, ...);

extern ssize_t read_file(const char* path, char* buff, ssize_t size);

extern int mkdirs(mode_t mode, const char* dir, ...);

extern int command(const char* command_format, ...);

extern ssize_t write_file(const char* file_path, const char* format, ...);

extern ssize_t append_file(const char* file_path, const char* format, ...);

extern ssize_t read_file_alloc(char* file_path, ssize_t read_size, char** p_content);

extern ssize_t cat_file(FILE* stream, const char* file_path_format, ...);

extern char** read_lines_alloc(int line_limit, const char* path_format, ...);

extern void free_pointer_array(void** array, int nr_items);

extern ssize_t print_string_array(FILE* stream, char** strings, int nr_strings, int with_index);

#    define __COMMON_FUNC_H__
#endif   // __COMMON_FUNC_H__
