#import <Foundation/Foundation.h>
#import <Virtualization/Virtualization.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <signal.h>
#include <fcntl.h>
#include <termios.h>

static struct termios g_saved_termios;
static BOOL g_raw_mode_active = NO;

static void restore_terminal(void) {
    if (g_raw_mode_active) {
        tcsetattr(STDIN_FILENO, TCSANOW, &g_saved_termios);
        g_raw_mode_active = NO;
    }
}

static void enable_raw_mode(void) {
    if (!isatty(STDIN_FILENO)) {
        return;
    }
    if (tcgetattr(STDIN_FILENO, &g_saved_termios) == 0) {
        struct termios raw = g_saved_termios;
        cfmakeraw(&raw);
        raw.c_oflag |= OPOST; // Keep \n -> \r\n mapping clean for stderr/host logs
        raw.c_cc[VMIN] = 1;
        raw.c_cc[VTIME] = 0;
        if (tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0) {
            g_raw_mode_active = YES;
            atexit(restore_terminal);
        }
    }
}

@interface BnucDelegate : NSObject <VZVirtualMachineDelegate>
@property (nonatomic, assign) int exitCode;
@property (nonatomic, assign) BOOL stopped;
@end

@implementation BnucDelegate
- (void)guestDidStopVirtualMachine:(VZVirtualMachine *)virtualMachine {
    self.exitCode = 0;
    self.stopped = YES;
    CFRunLoopStop(CFRunLoopGetMain());
}

- (void)virtualMachine:(VZVirtualMachine *)virtualMachine didStopWithError:(NSError *)error {
    fprintf(stderr, "bnuc-vz: VM stopped with error: %s\n", [[error localizedDescription] UTF8String]);
    self.exitCode = 1;
    self.stopped = YES;
    CFRunLoopStop(CFRunLoopGetMain());
}
@end

static int parse_int_arg(const char *s, const char *name) {
    char *end = NULL;
    long v = strtol(s, &end, 10);
    if (end == s || *end != '\0' || v <= 0) {
        fprintf(stderr, "bnuc-vz: invalid %s: %s\n", name, s);
        exit(2);
    }
    return (int)v;
}

static void usage(void) {
    fprintf(stderr,
        "usage: vz_vm --kernel PATH --initrd PATH --cmdline STR "
        "[--cpus N] [--memory MB] [--mount TAG:HOST_PATH[:ro]]... [--net] [--interactive] [--timeout SEC]\n");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *kernelPath = nil;
        NSString *initrdPath = nil;
        NSString *cmdline = @"console=hvc0";
        NSUInteger cpus = 2;
        NSUInteger memoryMB = 512;
        BOOL enableNet = NO;
        BOOL interactive = NO;
        int timeoutSec = 0;
        NSMutableArray<NSString *> *mounts = [NSMutableArray array];

        for (int i = 1; i < argc; i++) {
            NSString *arg = [NSString stringWithUTF8String:argv[i]];
            if ([arg isEqualToString:@"--kernel"] && i + 1 < argc) {
                kernelPath = [NSString stringWithUTF8String:argv[++i]];
            } else if ([arg isEqualToString:@"--initrd"] && i + 1 < argc) {
                initrdPath = [NSString stringWithUTF8String:argv[++i]];
            } else if ([arg isEqualToString:@"--cmdline"] && i + 1 < argc) {
                cmdline = [NSString stringWithUTF8String:argv[++i]];
            } else if ([arg isEqualToString:@"--cpus"] && i + 1 < argc) {
                cpus = (NSUInteger)parse_int_arg(argv[++i], "--cpus");
            } else if ([arg isEqualToString:@"--memory"] && i + 1 < argc) {
                memoryMB = (NSUInteger)parse_int_arg(argv[++i], "--memory");
            } else if ([arg isEqualToString:@"--mount"] && i + 1 < argc) {
                [mounts addObject:[NSString stringWithUTF8String:argv[++i]]];
            } else if ([arg isEqualToString:@"--net"]) {
                enableNet = YES;
            } else if ([arg isEqualToString:@"--interactive"]) {
                interactive = YES;
            } else if ([arg isEqualToString:@"--timeout"] && i + 1 < argc) {
                timeoutSec = parse_int_arg(argv[++i], "--timeout");
            } else if ([arg isEqualToString:@"--help"] || [arg isEqualToString:@"-h"]) {
                usage();
                return 0;
            } else {
                fprintf(stderr, "bnuc-vz: unknown arg: %s\n", argv[i]);
                usage();
                return 2;
            }
        }

        if (!kernelPath || !initrdPath) {
            fprintf(stderr, "bnuc-vz: --kernel and --initrd are required\n");
            usage();
            return 2;
        }

        NSURL *kernelURL = [NSURL fileURLWithPath:kernelPath];
        NSURL *initrdURL = [NSURL fileURLWithPath:initrdPath];
        VZLinuxBootLoader *bootLoader = [[VZLinuxBootLoader alloc] initWithKernelURL:kernelURL];
        bootLoader.initialRamdiskURL = initrdURL;
        bootLoader.commandLine = cmdline;

        VZVirtualMachineConfiguration *config = [[VZVirtualMachineConfiguration alloc] init];
        config.bootLoader = bootLoader;
        config.CPUCount = cpus;
        config.memorySize = (unsigned long long)memoryMB * 1024ULL * 1024ULL;
        config.entropyDevices = @[ [[VZVirtioEntropyDeviceConfiguration alloc] init] ];
        config.memoryBalloonDevices = @[ [[VZVirtioTraditionalMemoryBalloonDeviceConfiguration alloc] init] ];

        // Virtio serial console:
        //   interactive: host stdin/stdout wired directly to guest hvc0 (raw TTY)
        //   batch:       /dev/null -> guest stdin, guest stdout -> host stdout
        int devNull = -1;
        NSFileHandle *inHandle = nil;
        if (interactive) {
            enable_raw_mode();
            inHandle = [NSFileHandle fileHandleWithStandardInput];
        } else {
            devNull = open("/dev/null", O_RDONLY);
            inHandle = [[NSFileHandle alloc] initWithFileDescriptor:(devNull >= 0 ? devNull : STDIN_FILENO) closeOnDealloc:(devNull >= 0)];
        }
        NSFileHandle *outHandle = [NSFileHandle fileHandleWithStandardOutput];
        VZFileHandleSerialPortAttachment *serialAttachment =
            [[VZFileHandleSerialPortAttachment alloc] initWithFileHandleForReading:inHandle
                                                              fileHandleForWriting:outHandle];
        VZVirtioConsoleDeviceSerialPortConfiguration *serialConfig =
            [[VZVirtioConsoleDeviceSerialPortConfiguration alloc] init];
        serialConfig.attachment = serialAttachment;
        config.serialPorts = @[ serialConfig ];

        // Optional virtio-fs mounts: TAG:HOST_PATH[:ro]
        NSMutableArray<VZDirectorySharingDeviceConfiguration *> *fsDevices = [NSMutableArray array];
        for (NSString *spec in mounts) {
            NSArray<NSString *> *parts = [spec componentsSeparatedByString:@":"];
            if (parts.count < 2) {
                fprintf(stderr, "bnuc-vz: invalid --mount spec: %s\n", [spec UTF8String]);
                return 2;
            }
            NSString *tag = parts[0];
            NSString *hostPath = parts[1];
            BOOL readOnly = (parts.count >= 3 && [parts[2] isEqualToString:@"ro"]);
            VZSharedDirectory *sharedDir =
                [[VZSharedDirectory alloc] initWithURL:[NSURL fileURLWithPath:hostPath]
                                              readOnly:readOnly];
            VZSingleDirectoryShare *share = [[VZSingleDirectoryShare alloc] initWithDirectory:sharedDir];
            VZVirtioFileSystemDeviceConfiguration *fsConfig =
                [[VZVirtioFileSystemDeviceConfiguration alloc] initWithTag:tag];
            fsConfig.share = share;
            [fsDevices addObject:fsConfig];
        }
        if (fsDevices.count > 0) {
            config.directorySharingDevices = fsDevices;
        }

        // Optional NAT networking (air-gapped by default)
        if (enableNet) {
            VZVirtioNetworkDeviceConfiguration *netConfig = [[VZVirtioNetworkDeviceConfiguration alloc] init];
            netConfig.attachment = [[VZNATNetworkDeviceAttachment alloc] init];
            config.networkDevices = @[ netConfig ];
        }

        NSError *validateError = nil;
        if (![config validateWithError:&validateError]) {
            fprintf(stderr, "bnuc-vz: invalid VM config: %s\n", [[validateError localizedDescription] UTF8String]);
            return 1;
        }

        BnucDelegate *delegate = [[BnucDelegate alloc] init];
        VZVirtualMachine *vm = [[VZVirtualMachine alloc] initWithConfiguration:config];
        vm.delegate = delegate;

        __block BOOL timedOut = NO;
        __block BOOL startFailed = NO;

        [vm startWithCompletionHandler:^(NSError *error) {
            if (error != nil) {
                fprintf(stderr, "bnuc-vz: failed to start VM: %s\n", [[error localizedDescription] UTF8String]);
                startFailed = YES;
                delegate.exitCode = 1;
                delegate.stopped = YES;
                CFRunLoopStop(CFRunLoopGetMain());
            }
        }];

        dispatch_source_t timer = nil;
        if (timeoutSec > 0) {
            timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(timer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeoutSec * NSEC_PER_SEC),
                                      DISPATCH_TIME_FOREVER,
                                      100 * NSEC_PER_MSEC);
            dispatch_source_set_event_handler(timer, ^{
                if (!delegate.stopped) {
                    timedOut = YES;
                    delegate.exitCode = 124;
                    [vm stopWithCompletionHandler:^(NSError *err) {
                        delegate.stopped = YES;
                        CFRunLoopStop(CFRunLoopGetMain());
                    }];
                }
            });
            dispatch_resume(timer);
        }

        CFRunLoopRun();

        if (timer != nil) {
            dispatch_source_cancel(timer);
        }
        restore_terminal();

        if (timedOut) {
            fprintf(stderr, "\nbnuc-vz: sandbox timed out after %ds\n", timeoutSec);
            return 124;
        }
        return startFailed ? 1 : delegate.exitCode;
    }
}
