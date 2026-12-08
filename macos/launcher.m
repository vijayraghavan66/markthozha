#import <Foundation/Foundation.h>

/*
 * Keep a native, stable bundle identity alive while the repository's venv
 * Python process runs. TCC can then attribute microphone and screen-capture
 * requests to com.vijay.thozha3 instead of prompting for whichever Python or
 * Terminal executable happened to start the source checkout.
 */
int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSURL *bundleURL = [[NSBundle mainBundle] bundleURL];
        NSURL *projectURL = [bundleURL URLByDeletingLastPathComponent];
        NSString *project = projectURL.path;
        NSString *python = [project stringByAppendingPathComponent:@".venv/bin/python"];
        NSString *entry = [project stringByAppendingPathComponent:@"main.py"];

        if (![[NSFileManager defaultManager] isExecutableFileAtPath:python] ||
            ![[NSFileManager defaultManager] fileExistsAtPath:entry]) {
            NSLog(@"Thozha 3.0 needs its project .venv and main.py beside the app bundle.");
            return 127;
        }

        NSString *logDir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs"];
        [[NSFileManager defaultManager] createDirectoryAtPath:logDir
                                  withIntermediateDirectories:YES
                                                   attributes:@{NSFilePosixPermissions:@0700}
                                                        error:nil];
        NSString *logPath = [logDir stringByAppendingPathComponent:@"Thozha-3.0.log"];
        [[NSFileManager defaultManager] createFileAtPath:logPath
                                                contents:nil
                                              attributes:@{NSFilePosixPermissions:@0600}];
        NSFileHandle *log = [NSFileHandle fileHandleForWritingAtPath:logPath];
        [log seekToEndOfFile];

        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:python];
        task.currentDirectoryURL = projectURL;
        task.standardOutput = log;
        task.standardError = log;

        NSMutableArray<NSString *> *arguments = [NSMutableArray arrayWithObject:entry];
        for (int i = 1; i < argc; i++) {
            [arguments addObject:[NSString stringWithUTF8String:argv[i]] ?: @""];
        }
        task.arguments = arguments;

        NSError *error = nil;
        if (![task launchAndReturnError:&error]) {
            NSLog(@"Thozha's Python runtime could not start (%@).", error.localizedDescription);
            [log closeFile];
            return 126;
        }
        [task waitUntilExit];
        int status = (int)task.terminationStatus;
        [log closeFile];
        return status;
    }
}
