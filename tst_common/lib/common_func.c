// Time: 2024-12-03 16:06:31
// Desc: C公共函数

#include "common_func.h"
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <linux/limits.h>
#include <regex.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

int _print(const char* format, ...) {
    va_list ap;
    int     ret;
    char    buff[MAX_LOG_LEN] = {0};

    va_start(ap, format);
    ret = vsnprintf(buff, MAX_LOG_LEN - 1, format, ap);
    va_end(ap);

    if (buff[ret - 1] != '\n') {
        buff[ret]     = '\n';
        buff[ret + 1] = '\0';
    }
    fprintf(stderr, "%s", buff);

    return ret;
}

// 功能：判断路径是否为文件并且存在
// 参数：
//   path -- 文件路径
// 返回值：
//   0 -- 文件不存在
//   1 -- 文件存在
int is_file(const char* path, ...) {
    struct stat sb;
    va_list     ap;
    char        file_path[PATH_MAX];

    va_start(ap, path);
    vsnprintf(file_path, MAX_LOG_LEN - 1, path, ap);
    va_end(ap);

    if (stat(file_path, &sb) != 0) {
        return 0;
    }
    if (S_ISDIR(sb.st_mode)) {
        return 0;
    }
    return 1;
}

// 功能：判断路径是否为目录并且存在
// 参数：
//   path -- 文件路径
// 返回值：
//   0 -- 文件不存在
//   1 -- 文件存在
int is_dir(const char* path, ...) {
    struct stat sb;
    va_list     ap;
    char        file_path[PATH_MAX];

    va_start(ap, path);
    vsnprintf(file_path, MAX_LOG_LEN - 1, path, ap);
    va_end(ap);

    if (stat(file_path, &sb) != 0) {
        return 0;
    }
    if (S_ISDIR(sb.st_mode)) {
        return 1;
    }
    return 0;
}

// 功能：判断路径是否存在
// 参数：
//   path -- 文件路径
// 返回值：
//   0 -- 文件不存在
//   1 -- 文件存在
int is_exist(const char* path, ...) {
    va_list ap;
    char    file_path[PATH_MAX];

    va_start(ap, path);
    vsnprintf(file_path, MAX_LOG_LEN - 1, path, ap);
    va_end(ap);

    if (access(file_path, F_OK) == 0) {
        return 1;
    } else {
        return 0;
    }
}

// 功能：写字符串到文件
// 参数：
//   file_path -- 文件路径
//   format, ... -- 要写入的内容
// 返回值：
//    -1 -- 写入失败
//    * -- 写入的内容长度
ssize_t write_file(const char* file_path, const char* format, ...) {
    int     fd;
    ssize_t len, ret;
    va_list ap;
    char    buff[PAGE_SIZE] = {0};

    va_start(ap, format);
    vsnprintf(buff, PAGE_SIZE - 1, format, ap);
    va_end(ap);

    fd = open(file_path, O_CREAT | O_TRUNC | O_WRONLY, 0644);
    if (fd < 0) {
        perr("open %s fail", file_path);
        return -1;
    }
    len = strlen(buff);
    ret = write(fd, buff, len);
    if (ret < 0) {
        perr("write \"%s\" to %s fail\n", buff, file_path);
        close(fd);
        return -1;
    } else if (ret != len) {
        perr("write \"%s\" to %s expect return %d, but get %d", buff, file_path, len, ret);
    }
    close(fd);
    return ret;
}

// 功能：追加字符串到文件
// 参数：
//   file_path -- 文件路径
//   format, ... -- 要写入的内容
// 返回值：
//    -1 -- 写入失败
//    * -- 写入的内容大小
ssize_t append_file(const char* file_path, const char* format, ...) {
    int     fd;
    ssize_t len, ret;
    va_list ap;
    char    buff[PAGE_SIZE] = {0};

    va_start(ap, format);
    vsnprintf(buff, PAGE_SIZE - 1, format, ap);
    va_end(ap);

    fd = open(file_path, O_CREAT | O_APPEND | O_WRONLY);
    if (fd < 0) {
        perr("open %s fail", file_path);
        return -1;
    }
    len = strlen(buff);
    ret = write(fd, buff, len);
    close(fd);
    if (ret == -1) {
        perr("append \"%s\" to %s fail\n", buff, file_path);
        return -1;
    } else if (ret != len) {
        perr("append \"%s\" to %s expect return %d, but get %d", buff, file_path, len, ret);
    }
    return ret;
}

// 功能：读文件内容到p_content
// 参数：
//   file_path -- 文件路径
//   read_size -- 最多读取的内容长度，0表示不限制
//   p_content -- 读取的内容，需要调用者主动释放内存
// 返回值：
//    -1 -- 读文件失败
//    * -- 读到的内容大小
ssize_t read_file_alloc(char* file_path, ssize_t read_size, char** p_content) {
    FILE*   file             = NULL;
    ssize_t total_bytes_read = 0;
    ssize_t bytes_to_read;
    char    buffer[PAGE_SIZE];
    char*   temp_content = NULL;

    // 初始化 p_content，防止调用者使用未初始化的指针
    *p_content = NULL;

    if (read_size < 0) {
        perr("read size %ld invalid", read_size);
        return -1;
    }

    // 打开文件
    file = fopen(file_path, "r");
    if (file == NULL) {
        perr("open %s fail", file_path);
        return -1;
    }

    // 动态分配内存以存储文件读取的内容
    *p_content = (char*)malloc(1);   // 初始分配1个字节，为了便于后续的realloc
    if (*p_content == NULL) {
        perr("Error allocating memory 1");
        fclose(file);
        return -1;
    }

    // 读取文件，直到文件末尾或达到最大读取大小
    while (total_bytes_read < read_size) {
        // 计算本次要读取的字节数
        bytes_to_read =
            (read_size - total_bytes_read) < PAGE_SIZE ? (read_size - total_bytes_read) : PAGE_SIZE;

        ssize_t bytesRead = fread(buffer, 1, bytes_to_read, file);
        if (ferror(file)) {
            perr("Error reading file");
            free(*p_content);
            *p_content = NULL;
            fclose(file);
            return -1;
        }

        if (bytesRead == 0) {
            // 文件读取完毕
            break;
        }

        // 重新分配内存，以适应新读取的内容
        temp_content =
            (char*)realloc(*p_content, total_bytes_read + bytesRead + 1);   // +1 用于 '\0'
        if (temp_content == NULL) {
            perr("Error reallocating memory");
            free(*p_content);
            *p_content = NULL;
            fclose(file);
            return -1;
        }

        // 更新指针和总读取字节数
        *p_content = temp_content;
        memcpy(*p_content + total_bytes_read, buffer, bytesRead);
        total_bytes_read += bytesRead;
    }

    // 添加字符串结束符（如果读取的内容是文本文件，可以确保其是一个有效的 C 字符串）
    (*p_content)[total_bytes_read] = '\0';

    // 关闭文件
    fclose(file);

    return total_bytes_read;
}

// 功能：读文件内容到buff中
// 参数：
//   path -- 文件路径
//   buff -- 接收文件内容
//   size -- buff大小
// 返回值：
//   -1 -- 文件读取失败
//   其他 -- 读取到的文件内容长度
ssize_t read_file(const char* path, char* buff, ssize_t size) {
    int fd = open(path, O_RDONLY);
    if (fd < 0) {
        perror("Error opening file");
        return -1;
    }
    ssize_t ret = read(fd, buff, size);
    if (ret < 0) {
        perror("Error reading file");
        close(fd);
        return -1;
    }
    close(fd);
    return ret;
}

// 功能：读文件内容并输出到stream
// 参数：
//   stream -- 文件内容输出的目标流，默认为stdout
//   file_path_format, ... -- 文件路径
// 返回值：
//   -1 -- 文件读写失败
//   * -- 读取到的文件内容长度
ssize_t cat_file(FILE* stream, const char* file_path_format, ...) {
    va_list ap;
    char    file_path[PATH_MAX];
    char    buffer[PAGE_SIZE];

    va_start(ap, file_path_format);
    vsnprintf(file_path, MAX_LOG_LEN - 1, file_path_format, ap);
    va_end(ap);

    // 打开文件
    FILE* file = fopen(file_path, "r");
    if (file == NULL) {
        perr("open %s fail", file_path);
        return -1;
    }

    ssize_t total_bytes = 0;
    ssize_t bytes_read;

    if (stream == NULL) {
        stream = stdout;
    }

    while ((bytes_read = fread(buffer, 1, sizeof(buffer), file)) > 0) {
        if (fwrite(buffer, 1, bytes_read, stream) != bytes_read) {
            perr("write %ld fail", total_bytes);
            fclose(file);
            return -1;
        }
        total_bytes += bytes_read;
    }

    fclose(file);
    fflush(stream);
    return total_bytes;
}

// 功能：读文本文件指定行的内容到buff中
// 参数：
//   line -- 要读取内容的行号（从1开始）
//   buff -- 接收文件内容
//   size -- buff大小
//   path -- 文件路径
// 返回值：
//   -1 -- 文件读取失败
//   其他 -- 读取到的文件内容长度
ssize_t read_line(int line, char* buff, ssize_t size, const char* path_format, ...) {
    char    path[PATH_MAX];
    va_list args;

    va_start(args, path_format);
    vsnprintf(path, sizeof(path), path_format, args);
    va_end(args);

    int   i    = 0;
    FILE* file = NULL;
    if (line <= 0) {
        dbg("the line less then 0: %d", line);
        return -1;
    }
    file = fopen(path, "r");
    if (file == NULL) {
        dbg("open file %s fail, errno %d, error: %s", path, errno, strerror(errno));
        return -1;
    }
    while (i < line) {
        i++;
        if (fgets(buff, size, file) == NULL) {
            if (i == line) {
                // 刚好读到指定行的时候文件结束
                break;
            }
            // 文件读完了，但是行号还没有读到
            dbg("get line %d fail, buff: %s, errno %d, error: %s", i, buff, errno, strerror(errno));
            fclose(file);
            return -1;
        }
    }
    fclose(file);
    return strlen(buff);
}

// 功能：按行读取文本文件内容
// 参数：
//   path -- 文件路径
//   line_limit -- 要读取内容的行数，为0时表示不限制
//   output -- 按行返回读取到的文件内容
//   path_format, ... -- 文件路径
// 返回值：
//   NULL -- 文件读取失败
//   addr -- 读取到的文件内容字符串数组
char** read_lines_alloc(int line_limit, const char* path_format, ...) {
    char**  output;
    FILE*   file;
    char    path[PATH_MAX];
    va_list args;
    ssize_t lines_read      = 0;
    ssize_t output_capacity = 16, new_output_capacity;   // Initial output capacity

    if (line_limit < 0) {
        dbg("line_limit less then 0 invalid");
        return NULL;
    }

    // Construct the file path from the format and arguments
    va_start(args, path_format);
    vsnprintf(path, sizeof(path), path_format, args);
    va_end(args);

    // Open the file
    file = fopen(path, "r");
    if (file == NULL) {
        perr("open %s fail", path);
        return NULL;
    }

    // Dynamic array to hold lines
    output = (char**)malloc(output_capacity * sizeof(char*));
    if (*output == NULL) {
        perr("malloc output array fail");
        fclose(file);
        return NULL;
    }
    memset(output, 0, output_capacity * sizeof(char*));

    // Read the file line by line
    char*   line = NULL;
    size_t  len  = 0;
    ssize_t read, i;
    while ((read = getline(&line, &len, file)) != -1) {
        if (line_limit > 0 && lines_read >= line_limit) {
            break;
        }

        // Ensure there is enough capacity in the output array
        if (lines_read >= output_capacity) {
            new_output_capacity = output_capacity *= 2;
            char** new_output   = (char**)realloc(*output, new_output_capacity * sizeof(char*));
            if (new_output == NULL) {
                free(line);
                for (i = 0; i < lines_read; ++i) {
                    free(output[i]);
                }
                free(*output);
                fclose(file);
                return NULL;
            }
            memset(new_output + output_capacity, 0, output_capacity * sizeof(char*));
            output_capacity = new_output_capacity;
            output          = new_output;
        }
        output[lines_read] = line;
        line               = NULL;
        len                = 0;
        lines_read++;
    }

    fclose(file);

    return output;
}

// 功能：释放以指针方式组织的二维数组内存，nr_items为0时数组应以NULL结尾
// 参数：
//   array -- 指针数组地址
// 返回值：无
void free_pointer_array(void** array, int nr_items) {
    if (array == NULL) {
        dbg("array is NULL, free nothing");
        return;
    }
    int i;
    if (nr_items <= 0) {
        nr_items = INT_MAX;
    }
    for (i = 0; array[i] != NULL && i < nr_items; i++) {
        free(array[i]);
        array[i] = NULL;
    }
    free(array);
}

// 功能：打印字符串数组
// 参数：
//   stream -- 打印到流，默认为stdout
//   strings -- 字符串数组地址
//   nr_strings -- 字符串数组长度，为0时，自动计算
//   with_index -- 是否打印序号(从1开始)，0不打印，1打印
// 返回值：
//   -1 -- 打印失败
//   * -- 打印的行数
ssize_t print_string_array(FILE* stream, char** strings, int nr_strings, int with_index) {
    if (strings == NULL) {
        dbg("strings is NULL, print nothing");
        return -1;
    }
    if (stream == NULL) {
        stream = stdout;
    }
    ssize_t i, len;
    if (nr_strings <= 0) {
        nr_strings = INT_MAX;
    }
    for (i = 0; strings[i] != NULL && i < nr_strings; i++) {
        len = strlen(strings[i]);
        if (with_index) {
            fprintf(stream, "%d: %s%c", i + 1, strings[i], strings[i][len] == '\n' ? '\0' : '\n');
        } else {
            fprintf(stream, "%s%c", strings[i], strings[i][len] == '\n' ? '\0' : '\n');
        }
    }
    return i;
}

// 功能：创建多层目录
// 参数：
//   dir -- 目录
//   mode -- 目录权限
// 返回值：
//   -1 -- 创建失败
//    0 -- 创建成功
int mkdirs(mode_t mode, const char* dir, ...) {
    int     i;
    char    now_path[PATH_MAX];
    va_list ap;
    char    file_path[PATH_MAX];

    va_start(ap, dir);
    vsnprintf(file_path, MAX_LOG_LEN - 1, dir, ap);
    va_end(ap);

    for (i = 0; i < min(strlen(file_path), PATH_MAX - 1); i++) {
        if (file_path[i] != '/') {
            continue;
        }
        strncpy(now_path, file_path, i + 1);
        if (is_exist(now_path)) {
            if (is_dir(now_path)) {
                continue;
            } else {
                dbg("the path %s exist but not dir", now_path);
                return -1;
            }
        }
        if (mkdir(now_path, mode) != 0) {
            dbg("mkdir %s fail, errno %d, error: %s", now_path, errno, strerror(errno));
            return -1;
        }
    }
    if (mkdir(file_path, mode) != 0) {
        dbg("mkdir %s fail, errno %d, error: %s", file_path, errno, strerror(errno));
        return -1;
    }
    if (!is_dir(file_path)) {
        dbg("mkdirs %s fail", file_path);
        return -1;
    }
    return 0;
}

// 功能：执行命令
// 参数：
//   command_format -- 命令内容
// 返回值：同system函数
int command(const char* command_format, ...) {
    va_list ap;
    char    cmd[MAX_CMD_LEN] = {0};

    va_start(ap, command_format);
    (void)vsnprintf(cmd, MAX_CMD_LEN, command_format, ap);
    va_end(ap);

    return system(cmd);
}