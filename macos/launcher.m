#import <Foundation/Foundation.h>
#include <Python.h>
#include <fcntl.h>
#include <unistd.h>

/*
 * Thozha.app launcher.
 *
 * Python is embedded in this signed binary instead of being spawned as a
 * child. The running process is therefore Thozha.app itself (bundle id
 * com.vijay.thozha3): the Dock, Cmd-Tab, Spotlight and TCC privacy grants all
 * see "Thozha" with its own icon, not Homebrew's generic "Python".
 *
 * The project checkout (main.py + .venv) is located through the Info.plist
 * key ThozhaProjectPath written at install time, falling back to the
 * directory that contains the bundle (the in-repo development build).
 */
static NSString *ProjectDirectory(void) {
    NSBundle *bundle = [NSBundle mainBundle];
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *configured = [bundle objectForInfoDictionaryKey:@"ThozhaProjectPath"];
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];
    if (configured.length) [candidates addObject:[configured stringByExpandingTildeInPath]];
    [candidates addObject:[[bundle bundlePath] stringByDeletingLastPathComponent]];
    for (NSString *dir in candidates) {
        if ([fm fileExistsAtPath:[dir stringByAppendingPathComponent:@"main.py"]] &&
            [fm isExecutableFileAtPath:[dir stringByAppendingPathComponent:@".venv/bin/python"]]) {
            return dir;
        }
    }
    return nil;
}

static void RedirectOutputToLog(void) {
    NSString *logDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:logDir
                              withIntermediateDirectories:YES
                                               attributes:@{NSFilePosixPermissions: @0700}
                                                    error:nil];
    NSString *logPath = [logDir stringByAppendingPathComponent:@"Thozha.log"];
    int fd = open(logPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd >= 0) {
        dup2(fd, STDOUT_FILENO);
        dup2(fd, STDERR_FILENO);
        close(fd);
    }
}

int main(int argc, const char *argv[]) {
    NSString *project = nil;
    @autoreleasepool {
        project = ProjectDirectory();
        if (!project) {
            NSLog(@"Thozha cannot find its project (main.py + .venv). "
                  @"Re-run tools/install_thozha_app.sh from the project.");
            return 127;
        }
        if (!isatty(STDERR_FILENO)) RedirectOutputToLog();
        chdir(project.fileSystemRepresentation);
        setenv("THOZHA_APP_BUNDLE", [[NSBundle mainBundle] bundlePath].fileSystemRepresentation, 1);
        setenv("PYTHONUNBUFFERED", "1", 1);
    }

    NSString *python = [project stringByAppendingPathComponent:@".venv/bin/python"];
    NSString *entry = [project stringByAppendingPathComponent:@"main.py"];

    PyConfig config;
    PyConfig_InitPythonConfig(&config);
    config.parse_argv = 0;
    // Pointing the program name at the venv interpreter makes getpath read
    // .venv/pyvenv.cfg, so site-packages resolve exactly as `.venv/bin/python`.
    PyStatus status = PyConfig_SetBytesString(&config, &config.program_name, python.fileSystemRepresentation);
    if (PyStatus_Exception(status)) goto fail;
    status = PyConfig_SetBytesString(&config, &config.run_filename, entry.fileSystemRepresentation);
    if (PyStatus_Exception(status)) goto fail;
    {
        char **args = calloc((size_t)argc + 1, sizeof(char *));
        args[0] = (char *)entry.fileSystemRepresentation;
        for (int i = 1; i < argc; i++) args[i] = (char *)argv[i];
        // macOS adds -psn_* when launched from Finder on old systems; drop it.
        int n = 1;
        for (int i = 1; i < argc; i++) if (strncmp(argv[i], "-psn_", 5) != 0) args[n++] = args[i];
        status = PyConfig_SetBytesArgv(&config, n, args);
        free(args);
        if (PyStatus_Exception(status)) goto fail;
    }
    status = Py_InitializeFromConfig(&config);
    if (PyStatus_Exception(status)) goto fail;
    PyConfig_Clear(&config);
    return Py_RunMain();

fail:
    PyConfig_Clear(&config);
    if (PyStatus_IsExit(status)) return status.exitcode;
    Py_ExitStatusException(status);
    return 1;
}
