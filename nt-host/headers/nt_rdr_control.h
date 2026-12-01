/* Keep the version check working when DM_ROMFS names the app's GameData plug-in. */
#pragma once

#include "hle.h"

static inline int nt_rdr_read_version(const char *module_dir, char version[17]) {
    version[16] = '\0';
    int result = dm_control_read(0x3060, version, 16, NULL, 0);
    if (result != -1 || !module_dir || !*module_dir) return result;
    char path[1100];
    int size = snprintf(path, sizeof path, "%s/../control.nacp", module_dir);
    if (size < 0 || (size_t)size >= sizeof path) return -1;

    int fd = open(path, O_RDONLY);
    if (fd < 0) return -1;
    ssize_t n = pread(fd, version, 16, 0x3060);
    close(fd);
    return n == 16 ? 0 : -2;
}
