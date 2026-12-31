#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A display that exists only in software. macOS removes it when this object goes, and when the process ends.
/// It uses classes of CoreGraphics that Apple does not document, so they are looked up at run time and checked first.
@interface GlideVirtualDisplay : NSObject

/// Whether this macOS has the classes, with every method used here.
@property (class, readonly) BOOL isAvailable;

/// Nil when macOS refuses; `reason` then says why. Size in points, one pixel each.
+ (nullable instancetype)displayNamed:(NSString *)name
                                width:(uint32_t)width
                               height:(uint32_t)height
                               reason:(NSString *_Nullable *_Nullable)reason;

@property (readonly) CGDirectDisplayID displayID;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
