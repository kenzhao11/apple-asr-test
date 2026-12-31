#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs the block. Returns nil when it finishes, or "name: reason" when it raised an Objective-C exception.
FOUNDATION_EXPORT NSString * _Nullable HarkTryObjC(NS_NOESCAPE void (^block)(void));

NS_ASSUME_NONNULL_END
