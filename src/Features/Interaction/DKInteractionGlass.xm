//
//  DKInteractionGlass.xm
//  DYKiller
//
//  功能：右侧互动栏液态玻璃 —— 点赞/评论/收藏/分享按钮、头像、听音乐组件各垫一层玻璃。
//
//  实现要点（v2，修掉「位置对不上 / 滑动视频时位置乱跳」）：
//   - 玻璃挂在**图标（或头像、唱片）自己身上**，frame 直接取它的 bounds 外扩。
//     抖音怎么移动、缩放、做变换，玻璃都在同一坐标系里跟着走，不再靠栈布局时算一遍坐标；
//   - 因此不需要在每次栈布局里重算几何——只在图标换内容（bounds 变了）时更新一次；
//   - 触摸仍由按钮自己收：玻璃用 DKGlassFlexView 把 flex 触摸源指回按钮；
//   - 材质跟「底栏液态玻璃」同一套口径：Regular＝模糊，Clear＝清透 + 深色染色。
//

#import "DKInteractionGlass.h"

#import "DKGlassFlexView.h"
#import "DKGlassGuard.h"
#import "DKKeys.h"
#import "DKSettings.h"
#import "DKUtils.h"
#import "DouyinHeaders.h"

#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static char kDKInteractionGlassViewKey;
static char kDKInteractionGlassTokenKey;

// 各目标的圆钮外扩：按钮图标留白多一点，头像与唱片贴着边。
static const CGFloat kDKIGButtonPad = 7.0;
static const CGFloat kDKIGAvatarPad = 3.0;
static const CGFloat kDKIGMusicPad  = 2.0;
static const CGFloat kDKIGMinDiameter = 24.0;

static NSHashTable<AWEElementStackView *> *gDKInteractionGlassStacks;

BOOL DKInteractionGlassEnabled(void) {
    return DKGlassOSAvailable() && DKPrefBool(DKKeyInteractionGlass);
}

#pragma mark - 视图识别

static BOOL DKIGIsClass(UIView *view, NSString *className) {
    Class cls = NSClassFromString(className);
    return cls && [view isKindOfClass:cls];
}

static BOOL DKIGContainsClass(UIView *view, NSString *className) {
    if (!view) return NO;
    if (DKIGIsClass(view, className)) return YES;
    for (UIView *subview in view.subviews) {
        if (DKIGContainsClass(subview, className)) return YES;
    }
    return NO;
}

static NSUInteger DKIGCountClass(UIView *view, NSString *className) {
    if (!view) return 0;
    NSUInteger count = DKIGIsClass(view, className) ? 1 : 0;
    for (UIView *subview in view.subviews) count += DKIGCountClass(subview, className);
    return count;
}

static void DKIGCollectViews(UIView *root, NSString *className, NSMutableArray<UIView *> *result) {
    if (!root) return;
    if (DKIGIsClass(root, className)) [result addObject:root];
    for (UIView *subview in root.subviews) DKIGCollectViews(subview, className, result);
}

static BOOL DKIGIsRightStack(AWEElementStackView *stack) {
    if (!stack) return NO;
    if ([stack.accessibilityLabel isEqualToString:@"right"]) return YES;
    if (DKIGContainsClass(stack, @"AWEPlayInteractionUserProfileContainerView")) return YES;
    if (DKIGContainsClass(stack, @"AWEPlayInteractionListenFeedView")) return YES;

    NSUInteger buttons = DKIGCountClass(stack, @"AWEFeedVideoButton");
    BOOL hasLeftAnchor = DKIGContainsClass(stack, @"AWEFeedAnchorContainerView");
    return buttons >= 2 && !hasLeftAnchor;
}

#pragma mark - 载体（玻璃挂在图标下面）

static UIImageView *DKIGButtonIcon(UIView *button) {
    @try {
        id image = [button valueForKey:@"buttonImageView"];
        if ([image isKindOfClass:UIImageView.class]) return (UIImageView *)image;
    } @catch (__unused NSException *exception) {}
    @try {
        id image = [button valueForKey:@"aweImageView"];
        if ([image isKindOfClass:UIImageView.class]) return (UIImageView *)image;
    } @catch (__unused NSException *exception) {}
    for (UIView *subview in button.subviews) {
        if ([subview isKindOfClass:UIImageView.class] && !subview.hidden) return (UIImageView *)subview;
    }
    return nil;
}

static UIView *DKIGFirstImageView(UIView *root, BOOL requireVisible) {
    if (!root) return nil;
    if ([root isKindOfClass:UIImageView.class] && (!requireVisible || !root.hidden)) return root;
    for (UIView *subview in root.subviews) {
        UIView *found = DKIGFirstImageView(subview, requireVisible);
        if (found) return found;
    }
    return nil;
}

static UIGlassEffect *DKIGMakeEffect(UIUserInterfaceStyle style) API_AVAILABLE(ios(26.0)) {
    BOOL clear = DKPrefBool(DKKeyInteractionGlassClear);
    UIGlassEffect *effect = [UIGlassEffect effectWithStyle:
        clear ? UIGlassEffectStyleClear : UIGlassEffectStyleRegular];
    if (clear) effect.tintColor = DKGlassTintForStyle(style);
    effect.interactive = YES;
    return effect;
}

// 圆钮直径＝图标最长边 × 百分比（100–250%，默认 140%）。
static CGFloat DKIGDiameter(CGFloat iconSide) {
    NSInteger pct = DKPrefInteger(DKKeyInteractionGlassSize);
    if (pct <= 0) pct = 140;
    CGFloat side = iconSide * pct / 100.0;
    return MAX(side, 20.0);
}

static NSInteger DKIGStyleToken(UIView *host) {
    BOOL clear = DKPrefBool(DKKeyInteractionGlassClear);
    return (host.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark ? 1 : 0) * 2 + (clear ? 1 : 0);
}

#pragma mark - 铺玻璃

// host 是图标 / 头像 / 唱片本身。玻璃挂在**它的父视图**里、插在它下面一层：
// UIImageView 的子视图永远画在图像之上，直接塞进去会把图标盖住；
// 放在父视图同一坐标系里，host 怎么移动，玻璃每次布局跟着重算就对齐。
static void DKIGDressHost(UIView *host, UIView *touch, CGFloat pad) API_AVAILABLE(ios(26.0)) {
    (void)pad;
    UIView *parent = host.superview;
    if (!host || !parent || CGRectIsEmpty(host.bounds)) return;

    NSInteger token = DKIGStyleToken(host);
    UIVisualEffectView *glass = objc_getAssociatedObject(host, &kDKInteractionGlassViewKey);
    BOOL rebuild = !glass || [objc_getAssociatedObject(host, &kDKInteractionGlassTokenKey) integerValue] != token;

    if (rebuild) {
        if (glass) [glass removeFromSuperview];
        DKGlassFlexView *view = [[DKGlassFlexView alloc] initWithEffect:DKIGMakeEffect(host.traitCollection.userInterfaceStyle)];
        view.userInteractionEnabled = NO;       // 触摸留给原生按钮
        view.flexSourceView = touch;            // 按下动效跟着真正收触摸的那个视图
        view.clipsToBounds = YES;
        view.layer.cornerCurve = kCACornerCurveContinuous;
        objc_setAssociatedObject(host, &kDKInteractionGlassViewKey, view, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(host, &kDKInteractionGlassTokenKey, @(token), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        glass = view;
    }

    CGFloat iconSide = MAX(CGRectGetWidth(host.bounds), CGRectGetHeight(host.bounds));
    CGFloat side = DKIGDiameter(iconSide);
    CGRect frame = CGRectMake(CGRectGetMidX(host.frame) - side / 2.0,
                              CGRectGetMidY(host.frame) - side / 2.0, side, side);
    if (!CGRectEqualToRect(glass.frame, frame)) glass.frame = frame;
    CGFloat radius = MAX(CGRectGetWidth(frame), CGRectGetHeight(frame)) / 2.0;
    if (fabs(glass.layer.cornerRadius - radius) > 0.01) glass.layer.cornerRadius = radius;

    // 位置：紧贴 host 下面一层（host 换过父视图时跟着搬）。
    NSUInteger index = [parent.subviews indexOfObjectIdenticalTo:host];
    if (glass.superview != parent) {
        [glass removeFromSuperview];
        [parent insertSubview:glass atIndex:(index == NSNotFound ? 0 : index)];
    } else if (index != NSNotFound) {
        NSUInteger current = [parent.subviews indexOfObjectIdenticalTo:glass];
        if (current != NSNotFound && current > index) [parent insertSubview:glass atIndex:index];
    }
}

static void DKIGUndressHost(UIView *host) {
    if (!host) return;
    UIView *glass = objc_getAssociatedObject(host, &kDKInteractionGlassViewKey);
    if (!glass) return;
    [glass removeFromSuperview];
    objc_setAssociatedObject(host, &kDKInteractionGlassViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(host, &kDKInteractionGlassTokenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// 单个按钮 / 头像容器 / 唱片各自铺一次（布局回调里用）。
void DKInteractionGlassSyncView(UIView *view) {
    if (!DKInteractionGlassEnabled()) return;
    if (@available(iOS 26.0, *)) {
        if (DKIGIsClass(view, @"AWEPlayInteractionUserProfileContainerView")) {
            UIView *image = DKIGFirstImageView(view, NO);
            DKIGDressHost(image ?: view, view, kDKIGAvatarPad);
            return;
        }
        if (DKIGIsClass(view, @"AWEMusicCoverButton")) {
            DKIGDressHost(view, view, kDKIGMusicPad);
            return;
        }
        UIImageView *icon = DKIGButtonIcon(view);
        if (icon) DKIGDressHost(icon, view, kDKIGButtonPad);
    }
}

static void DKIGCollectTargets(UIView *stack, NSMutableArray<UIView *> *hosts) {
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    DKIGCollectViews(stack, @"AWEFeedVideoButton", buttons);
    for (UIView *button in buttons) {
        UIImageView *icon = DKIGButtonIcon(button);
        if (icon) [hosts addObject:icon];
    }
    NSMutableArray<UIView *> *avatars = [NSMutableArray array];
    DKIGCollectViews(stack, @"AWEPlayInteractionUserProfileContainerView", avatars);
    for (UIView *avatar in avatars) {
        UIView *image = DKIGFirstImageView(avatar, YES);
        if (image) [hosts addObject:image];
    }
    NSMutableArray<UIView *> *covers = [NSMutableArray array];
    DKIGCollectViews(stack, @"AWEMusicCoverButton", covers);
    for (UIView *cover in covers) [hosts addObject:cover];
}

static void DKIGTeardown(AWEElementStackView *stack) {
    NSMutableArray<UIView *> *hosts = [NSMutableArray array];
    DKIGCollectTargets(stack, hosts);
    for (UIView *host in hosts) DKIGUndressHost(host);
}

#pragma mark - 对外

void DKInteractionGlassApplyStack(AWEElementStackView *stack) {
    if (!DKIGIsRightStack(stack)) return;
    if (!gDKInteractionGlassStacks) gDKInteractionGlassStacks = [NSHashTable weakObjectsHashTable];
    [gDKInteractionGlassStacks addObject:stack];

    if (!DKInteractionGlassEnabled()) {
        DKIGTeardown(stack);
        return;
    }

    if (@available(iOS 26.0, *)) {
        NSMutableArray<UIView *> *buttons = [NSMutableArray array];
        DKIGCollectViews(stack, @"AWEFeedVideoButton", buttons);
        for (UIView *button in buttons) DKInteractionGlassSyncView(button);

        NSMutableArray<UIView *> *avatars = [NSMutableArray array];
        DKIGCollectViews(stack, @"AWEPlayInteractionUserProfileContainerView", avatars);
        for (UIView *avatar in avatars) DKInteractionGlassSyncView(avatar);

        NSMutableArray<UIView *> *covers = [NSMutableArray array];
        DKIGCollectViews(stack, @"AWEMusicCoverButton", covers);
        for (UIView *cover in covers) DKInteractionGlassSyncView(cover);

        // 栈布局时子视图 frame 可能还没落定，下一个 runloop 再补一次，避免「有时候没有」。
        __weak AWEElementStackView *weakStack = stack;
        dispatch_async(dispatch_get_main_queue(), ^{
            AWEElementStackView *strongStack = weakStack;
            if (!strongStack || !DKInteractionGlassEnabled()) return;
            NSMutableArray<UIView *> *btns = [NSMutableArray array];
            DKIGCollectViews(strongStack, @"AWEFeedVideoButton", btns);
            for (UIView *b in btns) DKInteractionGlassSyncView(b);
            NSMutableArray<UIView *> *avs = [NSMutableArray array];
            DKIGCollectViews(strongStack, @"AWEPlayInteractionUserProfileContainerView", avs);
            for (UIView *a in avs) DKInteractionGlassSyncView(a);
            NSMutableArray<UIView *> *cvs = [NSMutableArray array];
            DKIGCollectViews(strongStack, @"AWEMusicCoverButton", cvs);
            for (UIView *c in cvs) DKInteractionGlassSyncView(c);
        });
    }
}

void DKInteractionGlassRefresh(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ DKInteractionGlassRefresh(); });
        return;
    }
    for (AWEElementStackView *stack in gDKInteractionGlassStacks.allObjects) {
        [stack setNeedsLayout];
        [stack layoutIfNeeded];
    }
}

NSString *DKInteractionGlassStatus(void) {
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"互动栏玻璃=%d 清透=%d 系统可用=%d 可见栈=%lu\n",
        DKPrefBool(DKKeyInteractionGlass), DKPrefBool(DKKeyInteractionGlassClear),
        DKGlassOSAvailable(), (unsigned long)gDKInteractionGlassStacks.allObjects.count];

    if (@available(iOS 26.0, *)) {
        for (AWEElementStackView *stack in gDKInteractionGlassStacks.allObjects) {
            NSMutableArray<UIView *> *hosts = [NSMutableArray array];
            DKIGCollectTargets(stack, hosts);
            NSUInteger dressed = 0;
            for (UIView *host in hosts) {
                if (objc_getAssociatedObject(host, &kDKInteractionGlassViewKey)) dressed++;
            }
            [out appendFormat:@"  %@ frame=%@ 载体=%lu 已铺=%lu\n",
                NSStringFromClass(stack.class), NSStringFromCGRect(stack.frame),
                (unsigned long)hosts.count, (unsigned long)dressed];
        }
    }
    return out;
}

#pragma mark - 每个目标自己的布局回调

// 图标/头像/唱片是原生按钮的子视图，它们的 frame 在按钮自己的 layoutSubviews 里落定。
// 在这一层铺玻璃，拿到的永远是本帧的最终几何——滑动视频不会错位，也不会跳。
%group DKInteractionGlassHooks

%hook AWEFeedVideoButton
- (void)layoutSubviews { %orig; DKInteractionGlassSyncView(self); }
%end

%hook AWEPlayInteractionUserProfileContainerView
- (void)layoutSubviews { %orig; DKInteractionGlassSyncView(self); }
%end

%hook AWEMusicCoverButton
- (void)layoutSubviews { %orig; DKInteractionGlassSyncView(self); }
%end

%end

#pragma mark - 设置项注册

%ctor {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if ([d objectForKey:DKKeyInteractionGlass] == nil) {
        [d setBool:YES forKey:DKKeyInteractionGlass];
        [d setBool:NO forKey:DKKeyInteractionGlassClear];
        [d synchronize];
    }

    DKSettingsRegister(DKKeyInteractionGlass, ^AWESettingItemModel *{
        AWESettingItemModel *item = DKMakeGlassChoice(DKKeyInteractionGlass, DKKeyInteractionGlassClear,
                                                      @"互动栏玻璃", ^{
            DKInteractionGlassRefresh();
        });
        return DKSettingsWithInfo(item,
            [NSString stringWithFormat:@"给视频右侧的点赞、评论、收藏、分享按钮，以及头像和听音乐唱片，"
             @"垫上与底栏同口径的液态玻璃。模糊玻璃＝系统 Regular；清透玻璃＝Clear，露出更多背后画面。"
             @"玻璃挂在图标自己身上，滑动视频时不会错位。\n当前：%@",
             DKInteractionGlassStatus()]);
    });

    DKSettingsRegister(DKKeyInteractionGlassSize, ^AWESettingItemModel *{
        return DKMakeRangeSlider(DKKeyInteractionGlassSize, @"互动栏玻璃大小",
            @"按图标最长边的百分比放大玻璃圆钮：100% 贴着图标，140% 是默认的圆钮留白，250% 会连成一片。",
            100, 250, 140, ^(NSInteger value) {
                DKInteractionGlassRefresh();
            });
    });

    if (DKGlassOSAvailable()) {
        %init(DKInteractionGlassHooks);
    }
}
