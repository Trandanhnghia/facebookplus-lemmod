// "LEM mod" features: liquid glass, keyword filter, reel speed, HD photo upload.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <substrate.h>
#import <mach-o/dyld.h>
#import "FBPPrefs.h"

#define ON(k) [FBPPrefs.shared boolForKey:@k]

#pragma mark - Keyword filter

static id LEMGet(id object, NSString *key) {
    @try { return [object valueForKey:key]; } @catch (__unused NSException *e) { return nil; }
}

static NSArray<NSString *> *LEMWords(void) {
    NSString *raw = [FBPPrefs.shared stringForKey:@"lemHiddenWords"];
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *part in [raw componentsSeparatedByString:@","]) {
        NSString *w = [part stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (w.length) [words addObject:w.precomposedStringWithCanonicalMapping];
    }
    return words;
}

static BOOL LEMStoryMatches(id story, NSArray<NSString *> *words, int depth) {
    if (!story || depth > 1) return NO;
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    id message = LEMGet(LEMGet(story, @"message"), @"text");
    if ([message isKindOfClass:NSString.class]) [texts addObject:message];
    id actors = LEMGet(story, @"actors");
    if ([actors isKindOfClass:NSArray.class]) {
        for (id actor in actors) {
            id name = LEMGet(actor, @"name");
            if ([name isKindOfClass:NSString.class]) [texts addObject:name];
        }
    }
    for (NSString *text in texts) {
        NSString *t = text.precomposedStringWithCanonicalMapping;
        for (NSString *word in words) {
            if ([t rangeOfString:word options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
        }
    }
    return LEMStoryMatches(LEMGet(story, @"attachedStory"), words, depth + 1);
}

extern "C" BOOL FBPLEMModelIsHidden(id model) {
    NSString *name = NSStringFromClass([model class]);
    if (![name hasSuffix:@"FeedEdge"] && ![name hasSuffix:@"FeedUnitEdge"]) return NO;
    NSArray *words = LEMWords();
    return words.count && LEMStoryMatches(LEMGet(model, @"node"), words, 0);
}

#pragma mark - HD photo upload

static BOOL (*origHDEnabled)(id, SEL);
static BOOL newHDEnabled(id self, SEL _cmd) {
    return ON("lemPhotoHD") ? YES : origHDEnabled(self, _cmd);
}

typedef void (*LEMPrepare)(id, SEL, id, NSInteger, float, BOOL, BOOL, id, id, id, id, BOOL, id);
static LEMPrepare origPrepare;
static void newPrepare(id self, SEL _cmd, id photo, NSInteger dimension, float quality, BOOL ssim,
                       BOOL skip, id session, id waterfall, id logger, id logging,
                       BOOL provenance, id completion) {
    if (ON("lemPhotoHD") && dimension > 0 && dimension < 2048) {
        dimension = 2048;
        if (quality > 0 && quality < 0.9f) quality = 0.9f;
    }
    origPrepare(self, _cmd, photo, dimension, quality, ssim, skip, session, waterfall, logger,
                logging, provenance, completion);
}

#pragma mark - Keep reel speed

static void (*origSetRate)(id, SEL, double, id);
static void newSetRate(id self, SEL _cmd, double rate, id callsite) {
    if (ON("lemKeepSpeed") && [callsite isKindOfClass:NSString.class] &&
        [callsite hasPrefix:@"PlayerRateToggle"] && rate >= 0.25 && rate <= 4.0) {
        [FBPPrefs.shared setDouble:rate forKey:@"lemSpeed"];
    }
    origSetRate(self, _cmd, rate, callsite);
}

static void (*origStarted)(id, SEL, id, id);
static void newStarted(id self, SEL _cmd, id player, id info) {
    origStarted(self, _cmd, player, info);
    double speed = [FBPPrefs.shared doubleForKey:@"lemSpeed"];
    if (!ON("lemKeepSpeed") || speed < 0.25 || speed == 1.0 || !origSetRate) return;
    if ([player respondsToSelector:@selector(rate)]) {
        origSetRate(player, @selector(setRate:callsite:), speed, @"PlayerRateResetVDDComponent");
    }
}

#pragma mark - Liquid glass

static const NSInteger kLEMGlassTag = 0x4C454D;

static void LEMAddGlass(UIView *view, CGFloat radius) {
    Class cls = NSClassFromString(@"UIGlassEffect"); // iOS 26+
    if (!cls || !view.window || view.bounds.size.width < 1) return;
    UIVisualEffectView *glass = (UIVisualEffectView *)[view viewWithTag:kLEMGlassTag];
    if (!glass) {
        glass = [[UIVisualEffectView alloc] initWithEffect:(UIVisualEffect *)[[cls alloc] init]];
        glass.tag = kLEMGlassTag;
        glass.userInteractionEnabled = NO;
        glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [view insertSubview:glass atIndex:0];
    }
    glass.frame = view.bounds;
    glass.layer.cornerRadius = radius;
    glass.clipsToBounds = YES;
}

static BOOL LEMInside(UIView *view, NSArray<NSString *> *names) {
    for (UIResponder *r = view; r; r = r.nextResponder) {
        NSString *cls = NSStringFromClass(r.class);
        for (NSString *name in names) {
            if ([cls containsString:name]) return YES;
        }
    }
    return NO;
}

static void LEMStyleControl(UIView *v) {
    CGSize s = v.bounds.size;
    if (!v.window || s.width < 24 || s.height < 24) return;
    BOOL square = fabs(s.width - s.height) < 4;
    if (ON("lemGlassButtons") && s.width <= 56 && s.height <= 56 && LEMInside(v, @[ @"NavigationBar" ])) {
        LEMAddGlass(v, s.height / 2);
    } else if (ON("lemGlassReels") && square && s.width <= 110 &&
               LEMInside(v, @[ @"FBVideoHome", @"FBShorts" ])) {
        // only the play and seek discs in the middle of the screen
        CGPoint c = [v convertPoint:CGPointMake(s.width / 2, s.height / 2) toView:nil];
        CGFloat h = v.window.bounds.size.height;
        if (c.y > h * 0.35 && c.y < h * 0.65) LEMAddGlass(v, s.height / 2);
    } else if (ON("lemGlassMenu") && s.height >= 40 && s.height <= 120 &&
               LEMInside(v, @[ @"Bookmark", @"Sidebar", @"SideMenu" ])) {
        LEMAddGlass(v, 16);
    }
}

static void (*origMoved)(UIView *, SEL);
static void newMoved(UIView *self, SEL _cmd) {
    origMoved(self, _cmd);
    if (!self.window) return;
    __weak UIView *weakView = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ if (weakView) LEMStyleControl(weakView); });
}

static void (*origTextLayout)(UITextView *, SEL);
static void newTextLayout(UITextView *self, SEL _cmd) {
    origTextLayout(self, _cmd);
    UIView *box = self.superview;
    if (box && ON("lemGlassComposer") && box.bounds.size.height <= 160 &&
        LEMInside(self, @[ @"Comment" ])) {
        LEMAddGlass(box, MIN(box.bounds.size.height / 2, 22));
    }
}

#pragma mark - Install

static void LEMHook(const char *name, SEL sel, IMP imp, IMP *orig) {
    if (*orig) return;
    Class cls = objc_getClass(name);
    if (cls && class_getInstanceMethod(cls, sel)) MSHookMessageEx(cls, sel, imp, orig);
}

static void LEMInstall(void) {
    static NSObject *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    @synchronized (lock) {
        LEMHook("FBMediaUploadQualitySettingsService", sel_registerName("isHDPhotoUploadEnabled"),
                (IMP)newHDEnabled, (IMP *)&origHDEnabled);
        LEMHook("FBPhotoAssetUploadDataPreparer", sel_registerName("prepareUploadDataForPhotoAttachment:uploadDimension:compressionRate:shouldRequestSSIMScore:skipsMediaProcessing:session:waterfallId:logger:loggingBlock:includeProvenance:completionBlock:"),
                (IMP)newPrepare, (IMP *)&origPrepare);
        LEMHook("FBVideoPlaybackController", sel_registerName("setRate:callsite:"),
                (IMP)newSetRate, (IMP *)&origSetRate);
        LEMHook("FBShortsViewerVideoPlayerComponentController", sel_registerName("videoPlaybackControllerDidStartPlayback:info:"),
                (IMP)newStarted, (IMP *)&origStarted);
        LEMHook("FDSTouchStateAnnouncingControl", @selector(didMoveToWindow),
                (IMP)newMoved, (IMP *)&origMoved);
    }
}

static void LEMImageAdded(const struct mach_header *header, intptr_t slide) {
    LEMInstall();
}

%ctor {
    MSHookMessageEx(UITextView.class, @selector(layoutSubviews), (IMP)newTextLayout, (IMP *)&origTextLayout);
    _dyld_register_func_for_add_image(&LEMImageAdded);
}
