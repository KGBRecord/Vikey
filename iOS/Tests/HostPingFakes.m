#import "HostPingFakes.h"

@implementation VKFakeHostContext {
    void (^_pending)(void);
}

- (void)_willPerformHostCallback:(void (^)(void))callback {
    switch (self.mode) {
        case 1:
            [NSException raise:NSInvalidArgumentException
                        format:@"-[_NSXPCDistantObject ___nsx_pingHost:]: unrecognized selector sent to instance %p", self];
            break;
        case 2:
            callback();
            [NSException raise:NSInternalInconsistencyException format:@"after the callback"];
            break;
        case 3:
            _pending = callback;
            break;
        default:
            callback();
    }
}

- (void)reply {
    void (^p)(void) = _pending;
    _pending = nil;
    if (p) p();
}

@end

@implementation VKFakeOtherShape
- (void)_willPerformHostCallback:(NSString *)name {}
@end

void VKOpenWithStackBlock(VKFakeHostContext *context, NSInteger *runs) {
    // a block literal passed straight to a method stays on the stack under ARC
    [context _willPerformHostCallback:^{ *runs += 1; }];
}

__attribute__((noinline)) void VKScribbleStack(void) {
    volatile char junk[4096];
    for (int i = 0; i < 4096; i++) junk[i] = (char)0xA5;
}

NSString *VKCatchException(void (^NS_NOESCAPE block)(void)) {
    @try { block(); } @catch (NSException *e) { return e.reason ?: e.name; }
    return nil;
}
