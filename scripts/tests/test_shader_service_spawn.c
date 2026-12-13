#include "totk_shader_spawn.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

#define CHECK(expr) do { \
    if (!(expr)) { fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #expr); return 1; } \
} while (0)

static int check_signals(int is_parent)
{
    sigset_t mask;
    struct sigaction action;
    CHECK(sigprocmask(SIG_SETMASK, NULL, &mask) == 0);
    CHECK(sigismember(&mask, SIGCHLD) == is_parent);
    CHECK(sigaction(SIGUSR1, NULL, &action) == 0);
    CHECK(action.sa_handler == (is_parent ? SIG_IGN : SIG_DFL));
    return 0;
}

int main(int argc, char **argv)
{
    if (argc == 2) {
        CHECK(check_signals(0) == 0);
        CHECK(fcntl(atoi(argv[1]), F_GETFD) == -1 && errno == EBADF);
        return 0;
    }
    CHECK(argc == 1);
    struct sigaction ignore = {.sa_handler = SIG_IGN};
    sigemptyset(&ignore.sa_mask);
    CHECK(sigaction(SIGUSR1, &ignore, NULL) == 0);
    sigset_t blocked;
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGCHLD);
    CHECK(sigprocmask(SIG_BLOCK, &blocked, NULL) == 0);

    int fd = open("/dev/null", O_RDONLY);
    CHECK(fd > STDERR_FILENO);
    char fd_arg[20];
    snprintf(fd_arg, sizeof fd_arg, "%d", fd);
    char *child_argv[] = {argv[0], fd_arg, NULL};
    posix_spawn_file_actions_t actions;
    CHECK(posix_spawn_file_actions_init(&actions) == 0);
    CHECK(posix_spawn_file_actions_adddup2(&actions, STDERR_FILENO, STDERR_FILENO) == 0);
    posix_spawnattr_t attrs;
    CHECK(shader_service_spawn_attrs(&attrs) == 0);

    for (int use_path_search = 0; use_path_search <= 1; use_path_search++) {
        pid_t child;
        int error = use_path_search ? posix_spawnp(&child, argv[0], &actions, &attrs, child_argv, environ)
                                    : posix_spawn(&child, argv[0], &actions, &attrs, child_argv, environ);
        CHECK(error == 0);
        int status;
        pid_t waited;
        do { waited = waitpid(child, &status, 0); } while (waited == -1 && errno == EINTR);
        CHECK(waited == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
        CHECK(check_signals(1) == 0);
        CHECK(fcntl(fd, F_GETFD) >= 0);
    }

    posix_spawnattr_destroy(&attrs);
    posix_spawn_file_actions_destroy(&actions);
    close(fd);
    puts("PASS: shader service child signals and file descriptors (posix_spawn and posix_spawnp)");
    return 0;
}
