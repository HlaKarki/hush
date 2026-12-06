#include <spawn.h>
#include <stdio.h>
#include <string.h>

extern char **environ;
int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attrs, int disclaim);

// macOS counts a child as the app that started it and opens Hush's guarded profile folder to it, so this starts the program as its own app.
int main(int argc, char *argv[]) {
    if (argc < 2) return 64;
    posix_spawnattr_t attrs;
    posix_spawnattr_init(&attrs);
    posix_spawnattr_setflags(&attrs, POSIX_SPAWN_SETEXEC);
    int failed = responsibility_spawnattrs_setdisclaim(&attrs, 1);
    // A plain exec would hand the program Hush's access, so a failed disclaim ends here.
    if (!failed) failed = posix_spawn(NULL, argv[1], NULL, &attrs, argv + 1, environ);
    fprintf(stderr, "hush-disclaim: %s: %s\n", argv[1], strerror(failed));
    return 71;
}
