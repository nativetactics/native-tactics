#ifndef TOTK_SHADER_SPAWN_H
#define TOTK_SHADER_SPAWN_H

#include <signal.h>
#include <spawn.h>

static inline int shader_service_spawn_attrs(posix_spawnattr_t *attrs)
{
    int error = posix_spawnattr_init(attrs);
    if (error) return error;

    // GCD workers can block SIGCHLD. Darwin can also preserve signal
    // dispositions or flags through exec that interfere with the translator.
    sigset_t mask, defaults;
    sigemptyset(&mask);
    sigfillset(&defaults);
    error = posix_spawnattr_setsigmask(attrs, &mask);
    if (!error) error = posix_spawnattr_setsigdefault(attrs, &defaults);
    if (!error) {
        error = posix_spawnattr_setflags(attrs, POSIX_SPAWN_CLOEXEC_DEFAULT |
                                               POSIX_SPAWN_SETSIGMASK |
                                               POSIX_SPAWN_SETSIGDEF);
    }
    if (error) posix_spawnattr_destroy(attrs);
    return error;
}

#endif
