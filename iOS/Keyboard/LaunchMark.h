#import <Foundation/Foundation.h>

/// The launch log's file, in the keyboard's own Library/Caches (Shared/LaunchLog.swift has the same name).
#define VK_LAUNCH_FILE "launch-log.txt"

/// Seconds since the phone booted (sleep included) when this process started: the "+ms" of the later lines.
double VKLaunchUptime(void);

/// Appends this process's S line to `path` (the constructor does it at launch; public for the tests).
void VKWriteLaunchLine(const char *path);
