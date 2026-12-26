#include <err.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

// Launch Services starts outside the terminal. Preserve the user's zsh
// login environment, but leave other shells alone.
static char *login_shell(void)
{
    char *shell = getenv("SHELL");
    if (shell && *shell) {
        const char *slash = strrchr(shell, '/');
        if (strcmp(slash ? slash + 1 : shell, "zsh") != 0)
            return NULL;
        if (*shell == '/' && access(shell, X_OK) == 0)
            return shell;
    }
    if (setenv("SHELL", "/bin/zsh", 1) != 0)
        err(1, "setenv");
    return "/bin/zsh";
}

int main(int argc, char **argv)
{
    if (argc < 1)
        errx(1, "Missing launcher argument");

    // Resolve the installed bundle before the login shell changes directory.
    char path[PATH_MAX], resolved[PATH_MAX];
    uint32_t size = sizeof(path);
    if (_NSGetExecutablePath(path, &size) != 0)
        errx(1, "Nagi launcher path is too long");
    if (!realpath(path, resolved))
        err(1, "%s", path);
    if (asprintf(&argv[0], "%s/nagi", dirname(resolved)) < 0)
        err(1, "asprintf");

    char *shell = login_shell();
    if (!shell) {
        execv(argv[0], argv);
        err(1, "%s", argv[0]);
    }

    // Spotlight starts in /. Resolve relative ZDOTDIR and profile paths
    // from home, as in a fresh terminal login.
    const char *home = getenv("HOME");
    if (home && *home && getcwd(path, sizeof(path)) && strcmp(path, "/") == 0) {
        if (chdir(home) != 0)
            warn("%s", home);
    }

    char **args = calloc(argc + 4, sizeof(*args));
    if (!args)
        err(1, "calloc");
    args[0] = shell;
    args[1] = "-lc";
    args[2] = "exec \"$0\" \"$@\"";
    memcpy(args + 3, argv, (argc + 1) * sizeof(*args));
    execv(shell, args);
    err(1, "%s", shell);
}
