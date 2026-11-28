//
//  DKEdgeFade.m
//  DYKiller
//
//  渐变模糊过渡带。
//
//  做法：一条 UIVisualEffectView 贴在表格上沿/下沿，用 CAGradientLayer 做 mask——
//  mask 的黑色不透明处保留模糊、透明处完全透出下面的列表，于是模糊沿边缘自然淡出。
//
//  两条纪律：
//   · 只补系统没做的：iOS 26 的 UIScrollView 自带 topEdgeEffect / bottomEdgeEffect，
//     已经显示的那一侧不再叠一层，避免双重模糊；
//   · 过渡带插在表格正上方（insertSubview:aboveSubview:），输入栏等后来加进来的兄弟视图
//     依旧压在过渡带之上，不会被盖住。
//

#import "DKEdgeFade.h"

#import "DKKeys.h"
#import "DKUtils.h"

#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static char kDKEdgeFadeTopKey;
static char kDKEdgeFadeBottomKey;

// 过渡带高度：跟列表高度成比例，但夹在一个好看的区间里。
static CGFloat DKEdgeFadeHeight(UIView *container) {
    return MIN(MAX(CGRectGetHeight(container.bounds) * 0.14, 72.0), 120.0);
}

BOOL DKEdgeFadeEnabled(void) {
    return DKPrefBool(DKKeyEdgeFade);
}

#pragma mark - 过渡带

@interface DKEdgeFadeBand : NSObject
@property (nonatomic, strong) UIVisualEffectView *view;
@property (nonatomic, strong) UIView *maskView;
@property (nonatomic, strong) CAGradientLayer *gradient;
@property (nonatomic) BOOL isTop;
@end

@implementation DKEdgeFadeBand

- (instancetype)initWithTop:(BOOL)isTop {
    if ((self = [super init])) {
        _isTop = isTop;
        _view = [[UIVisualEffectView alloc] initWithEffect:
                 [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterial]];
        _view.userInteractionEnabled = NO;
        _view.clipsToBounds = YES;

        _maskView = [[UIView alloc] init];
        _maskView.userInteractionEnabled = NO;
        _gradient = [CAGradientLayer layer];
        // 顶部带：上黑下透明；底部带反过来。
        _gradient.colors = isTop
            ? @[ (id)UIColor.blackColor.CGColor, (id)UIColor.clearColor.CGColor ]
            : @[ (id)UIColor.clearColor.CGColor, (id)UIColor.blackColor.CGColor ];
        _gradient.startPoint = CGPointMake(0.5, 0.0);
        _gradient.endPoint = CGPointMake(0.5, 1.0);
        [_maskView.layer addSublayer:_gradient];
        _view.maskView = _maskView;
    }
    return self;
}

- (void)layoutInContainer:(UIView *)container tableFrame:(CGRect)tableFrame height:(CGFloat)height {
    CGFloat y = self.isTop ? CGRectGetMinY(tableFrame) : CGRectGetMaxY(tableFrame) - height;
    CGRect frame = CGRectMake(CGRectGetMinX(tableFrame), y, CGRectGetWidth(tableFrame), height);
    if (!CGRectEqualToRect(self.view.frame, frame)) self.view.frame = frame;
    if (!CGRectEqualToRect(self.maskView.frame, self.view.bounds)) self.maskView.frame = self.view.bounds;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.gradient.frame = self.maskView.bounds;
    [CATransaction commit];
}

@end

#pragma mark - 系统自带边缘效果

// iOS 26 的 UIScrollView.topEdgeEffect / bottomEdgeEffect。用 KVC 取，低系统上就是不响应，
// 免得把 iOS 26 的符号写死在逐帧路径上。
static BOOL DKEdgeFadeSystemEffectVisible(UIScrollView *table, NSString *key) {
    @try {
        id effect = [table valueForKey:key];
        if (!effect) return NO;
        id hidden = [effect valueForKey:@"hidden"];
        return hidden ? ![hidden boolValue] : YES;
    } @catch (__unused NSException *exception) {
        return NO;
    }
}

#pragma mark - 同步

static DKEdgeFadeBand *DKEdgeFadeBandFor(UIScrollView *table, BOOL isTop) {
    char *key = isTop ? &kDKEdgeFadeTopKey : &kDKEdgeFadeBottomKey;
    DKEdgeFadeBand *band = objc_getAssociatedObject(table, key);
    if (!band) {
        band = [[DKEdgeFadeBand alloc] initWithTop:isTop];
        objc_setAssociatedObject(table, key, band, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return band;
}

static void DKEdgeFadeDetach(DKEdgeFadeBand *band, char *key, UIScrollView *table) {
    if (!band) return;
    [band.view removeFromSuperview];
    objc_setAssociatedObject(table, key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void DKEdgeFadeSync(UIScrollView *table) {
    if (!table) return;

    UIView *container = table.superview;
    NSArray<NSNumber *> *wanted = nil;
    CGFloat height = 0.0;
    CGRect tableFrame = CGRectZero;

    if (DKEdgeFadeEnabled() && container && !CGRectIsEmpty(table.bounds)) {
        BOOL top = !DKEdgeFadeSystemEffectVisible(table, @"topEdgeEffect");
        BOOL bottom = !DKEdgeFadeSystemEffectVisible(table, @"bottomEdgeEffect");
        wanted = @[ @(top), @(bottom) ];
        height = DKEdgeFadeHeight(container);
        tableFrame = table.frame;
    }

    for (int i = 0; i < 2; i++) {
        BOOL isTop = (i == 0);
        DKEdgeFadeBand *band = objc_getAssociatedObject(table, isTop ? &kDKEdgeFadeTopKey : &kDKEdgeFadeBottomKey);
        BOOL need = wanted && [wanted[i] boolValue];

        if (!need) {
            DKEdgeFadeDetach(band, isTop ? &kDKEdgeFadeTopKey : &kDKEdgeFadeBottomKey, table);
            continue;
        }
        band = DKEdgeFadeBandFor(table, isTop);
        if (band.view.superview != container) {
            [band.view removeFromSuperview];
            [container insertSubview:band.view aboveSubview:table];
        }
        [band layoutInContainer:container tableFrame:tableFrame height:height];
    }
}

NSString *DKEdgeFadeStatus(void) {
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"上下模糊过渡=%d\n", DKEdgeFadeEnabled()];
    return out;
}
