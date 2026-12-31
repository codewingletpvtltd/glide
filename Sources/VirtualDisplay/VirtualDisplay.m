#import "VirtualDisplay.h"

// Declared only so the calls below have types. The classes are found with NSClassFromString, so nothing here is linked.
@interface CGVirtualDisplayDescriptor : NSObject
@property (retain) NSString *name;
@property uint32_t maxPixelsWide;
@property uint32_t maxPixelsHigh;
@property CGSize sizeInMillimeters;
@property uint32_t productID;
@property uint32_t vendorID;
@property uint32_t serialNum;
@property (retain) dispatch_queue_t queue;
@end

@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate;
@end

@interface CGVirtualDisplaySettings : NSObject
@property uint32_t hiDPI;
@property (retain) NSArray *modes;
@end

@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor *)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings *)settings;
@property (readonly) uint32_t displayID;
@end

static BOOL has(Class type, NSArray<NSString *> *selectors) {
    if (!type) return NO;
    for (NSString *selector in selectors) {
        if (![type instancesRespondToSelector:NSSelectorFromString(selector)]) return NO;
    }
    return YES;
}

@implementation GlideVirtualDisplay {
    CGVirtualDisplay *_display;
}

+ (BOOL)isAvailable {
    return has(NSClassFromString(@"CGVirtualDisplayDescriptor"),
               @[@"setName:", @"setMaxPixelsWide:", @"setMaxPixelsHigh:", @"setSizeInMillimeters:", @"setProductID:", @"setVendorID:", @"setSerialNum:", @"setQueue:"])
        && has(NSClassFromString(@"CGVirtualDisplayMode"), @[@"initWithWidth:height:refreshRate:"])
        && has(NSClassFromString(@"CGVirtualDisplaySettings"), @[@"setModes:", @"setHiDPI:"])
        && has(NSClassFromString(@"CGVirtualDisplay"), @[@"initWithDescriptor:", @"applySettings:", @"displayID"]);
}

+ (instancetype)displayNamed:(NSString *)name width:(uint32_t)width height:(uint32_t)height reason:(NSString **)reason {
    NSString *why = nil;
    GlideVirtualDisplay *made = nil;
    if (!self.isAvailable) {
        why = @"this version of macOS does not offer virtual displays";
    } else {
        @try {
            CGVirtualDisplayDescriptor *descriptor = [NSClassFromString(@"CGVirtualDisplayDescriptor") new];
            descriptor.name = name;
            descriptor.maxPixelsWide = width;
            descriptor.maxPixelsHigh = height;
            // About 110 points an inch, like an ordinary monitor.
            descriptor.sizeInMillimeters = CGSizeMake(width * 25.4 / 110, height * 25.4 / 110);
            // Always the same three, so macOS knows it for one display and does not remember a new one each time.
            descriptor.vendorID = 0x474C;
            descriptor.productID = 0x4944;
            descriptor.serialNum = 1;
            descriptor.queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
            CGVirtualDisplay *display = [[NSClassFromString(@"CGVirtualDisplay") alloc] initWithDescriptor:descriptor];
            CGVirtualDisplaySettings *settings = [NSClassFromString(@"CGVirtualDisplaySettings") new];
            settings.hiDPI = 0;
            settings.modes = @[[[NSClassFromString(@"CGVirtualDisplayMode") alloc] initWithWidth:width height:height refreshRate:60]];
            if (!display || display.displayID == kCGNullDirectDisplay) {
                why = @"macOS did not create the virtual display";
            } else if (![display applySettings:settings]) {
                why = @"macOS refused the size of the virtual display";
            } else {
                made = [[self alloc] initPrivately];
                made->_display = display;
            }
        } @catch (NSException *exception) {
            made = nil;
            why = exception.reason ?: exception.name;
        }
    }
    if (reason) *reason = why;
    return made;
}

- (instancetype)initPrivately {
    return [super init];
}

- (CGDirectDisplayID)displayID {
    return _display.displayID;
}

@end
