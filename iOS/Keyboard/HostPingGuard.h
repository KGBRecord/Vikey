#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Wraps `-_willPerformHostCallback:` of `cls` so an exception thrown before the callback ran runs the callback
/// instead of killing the keyboard (see HostPingGuard.m). NO when `cls` has no such method. Public for the tests.
BOOL VKGuardHostCallback(Class _Nullable cls);

/// Whether `cls` has `-_willPerformHostCallback:` in the shape the guard wraps (else it isn't installed).
BOOL VKHostCallbackFits(Class _Nullable cls);

/// How many exceptions the guard turned into a plain callback in this process.
NSInteger VKHostPingGuardCatches(void);

NS_ASSUME_NONNULL_END
