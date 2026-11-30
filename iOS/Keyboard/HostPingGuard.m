#import "HostPingGuard.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <unistd.h>

// When a text field asks for the keyboard, iOS's ExtensionFoundation runs
// -[EXExtensionContextImplementation _willPerformHostCallback:]: it pings the host through an NSXPC proxy and runs
// the callback on the reply, or runs it right away when the proxy can't take the ping. Sometimes the proxy says it
// can and then throws "-[_NSXPCDistantObject ___nsx_pingHost:]: unrecognized selector" (iOS 26-27), or the logging
// of that failure throws "encodeWithOSLogCoder:" (iOS 18). Nothing catches it, so the keyboard dies before any of
// our code runs and iOS shows its own keyboard: 14 crash reports from 12 phones in two weeks of November 2026,
// Vikey 1.0.2-1.0.5, Tony's iPhone among them. Every report has the same two ExtensionFoundation frames and no
// Vikey frame. The guard does what iOS does without the ping: it runs the callback.

static NSInteger catches = 0;

NSInteger VKHostPingGuardCatches(void) { return catches; }

static Method VKHostCallbackMethod(Class cls) {
    Method m = cls ? class_getInstanceMethod(cls, NSSelectorFromString(@"_willPerformHostCallback:")) : NULL;
    // only the shape we read in iOS 26.5: one argument, the callback block ("@?"), returning nothing
    if (!m || method_getNumberOfArguments(m) != 3) return NULL;
    char ret[8] = {0}, arg[8] = {0};
    method_getReturnType(m, ret, sizeof ret);
    method_getArgumentType(m, 2, arg, sizeof arg);
    return strcmp(ret, "v") == 0 && strcmp(arg, "@?") == 0 ? m : NULL;
}

BOOL VKHostCallbackFits(Class cls) { return VKHostCallbackMethod(cls) != NULL; }

BOOL VKGuardHostCallback(Class cls) {
    SEL sel = NSSelectorFromString(@"_willPerformHostCallback:");
    Method m = VKHostCallbackMethod(cls);
    if (!m) return NO;

    void (*original)(id, SEL, id) = (void (*)(id, SEL, id))method_getImplementation(m);
    IMP guarded = imp_implementationWithBlock(^(id context, void (^callback)(void)) {
        if (!callback) { original(context, sel, callback); return; }
        // iOS passes a block that still lives on its caller's stack, and the ping's reply runs it later: keep a copy
        // (capturing it as a plain object only retained it, and the reply then jumped into a dead stack frame)
        void (^kept)(void) = [callback copy];
        __block BOOL ran = NO;
        void (^once)(void) = ^{ ran = YES; kept(); };
        @try {
            original(context, sel, once);
        } @catch (NSException *e) {
            if (ran) @throw;   // the callback itself threw (our keyboard's own code): not ours to hide
            catches += 1;
            kept();
        }
    });
    method_setImplementation(m, guarded);
    return YES;
}

#if DEBUG
// Simulator check of the guard (DEBUG builds only). While `/tmp/vikey-host-ping-fault` exists (it must exist when the
// keyboard's process starts), each ping to the host throws the way it does on the phones; add
// `/tmp/vikey-host-ping-unguarded` to see the crash without the guard. Remove the fault file to see the next opening
// in the same process come up normally.
static void VKInjectHostPingFault(void) {
    if (access("/tmp/vikey-host-ping-fault", F_OK) != 0) return;
    SEL ping = NSSelectorFromString(@"___nsx_pingHost:");
    IMP fail = imp_implementationWithBlock(^(id obj, void (^reply)(void)) {
        if (access("/tmp/vikey-host-ping-fault", F_OK) == 0) {
            [NSException raise:NSInvalidArgumentException
                        format:@"-[_NSXPCDistantObject ___nsx_pingHost:]: unrecognized selector sent to instance %p (injected)", obj];
        }
        ((void (*)(id, SEL, id))_objc_msgForward)(obj, ping, reply);   // as without this method: NSXPC sends the ping
    });
    class_addMethod(NSClassFromString(@"_NSXPCDistantObject"), ping, fail, "v24@0:8@?16");
}
#endif

__attribute__((constructor)) static void VKInstallHostPingGuard(void) {
#if DEBUG
    VKInjectHostPingFault();
    if (access("/tmp/vikey-host-ping-unguarded", F_OK) == 0) return;
#endif
    VKGuardHostCallback(NSClassFromString(@"EXExtensionContextImplementation"));
}
