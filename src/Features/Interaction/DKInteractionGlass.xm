//
//  DKInteractionGlass.xm
//  DYKiller
//
//  功能：右侧互动栏液态玻璃 —— 给点赞、评论、收藏、分享等按钮垫上圆钮玻璃。
//
//  实现：
//   - 玻璃是 AWEFeedVideoButton 的子视图（index 0，压在图标下面），抖音图标与数字照常绘制；
//   - 触摸仍由按钮自己收：玻璃用 DKGlassFlexView 把 flex 触摸源指回按钮，
//     按下时的透镜/高亮动效与系统的按钮玻璃同源；
//   - 圆钮直径跟图标走（图标边长 + 固定外扩），抖音换图标、缩放行时自动跟随；
//   - 材质跟「底栏液态玻璃」同一套口径：Regular＝模糊玻璃，Clear＝清透玻璃，染色取 DKGlassTintForStyle；
//   - 只作用于右侧栈。左侧昵称/文案区、评论区、分享面板都不受影响。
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
static char kDKInteractionGlassStyleKey;

// 图标四周外扩，决定圆钮比图标大多少。
static const CGFloat kDKInteractionGlassPad = 7.0;
// 圆钮最小直径：图标过小时不至于糊成一团。
static const CGFloat kDKInteractionGlassMinDiameter = 26.0;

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

// 判定与 DKInteractionAppearance 的右侧栈一致：无障碍标签「right」、含头像/听音乐组件，
// 或没有左侧锚点的两枚以上互动按钮。
static BOOL DKIGIsRightStack(AWEElementStackView *stack) {
    if (!stack) return NO;
    if ([stack.accessibilityLabel isEqualToString:@"right"]) return YES;
    if (DKIGContainsClass(stack, @"AWEPlayInteractionUserProfileContainerView")) return YES;
    if (DKIGContainsClass(stack, @"AWEPlayInteractionListenFeedView")) return YES;

    NSUInteger buttons = DKIGCountClass(stack, @"AWEFeedVideoButton");
    BOOL hasLeftAnchor = DKIGContainsClass(stack, @"AWEFeedAnchorContainerView");
    return buttons >= 2 && !hasLeftAnchor;
}

#pragma mark - 图标与材质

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

// 与底栏悬浮玻璃同一套档位：清透档关＝系统 Regular，开＝Clear + 深色染色。
static UIGlassEffect *DKIGMakeEffect(UIUserInterfaceStyle style) API_AVAILABLE(ios(26.0)) {
    BOOL clear = DKPrefBool(DKKeyInteractionGlassClear);
    UIGlassEffect *effect = [UIGlassEffect effectWithStyle:
        clear ? UIGlassEffectStyleClear : UIGlassEffectStyleRegular];
    if (clear) effect.tintColor = DKGlassTintForStyle(style);
    effect.interactive = YES;
    return effect;
}

// 档位标识：深色与否 + 清透与否，任一变化就重建 effect。
static NSInteger DKIGStyleToken(UIView *button) {
    BOOL clear = DKPrefBool(DKKeyInteractionGlassClear);
    return (button.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark ? 1 : 0) * 2 + (clear ? 1 : 0);
}

#pragma mark - 圆钮

static void DKIGRemoveButton(UIView *button) {
    UIView *glass = objc_getAssociatedObject(button, &kDKInteractionGlassViewKey);
    if (!glass) return;
    [glass removeFromSuperview];
    objc_setAssociatedObject(button, &kDKInteractionGlassViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, &kDKInteractionGlassStyleKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void DKIGApplyButton(UIView *button) API_AVAILABLE(ios(26.0)) {
    if (!button || button.hidden) return;

    UIImageView *icon = DKIGButtonIcon(button);
    if (!icon || icon.hidden || CGRectIsEmpty(icon.bounds)) {
        // 图标还没画出来（复用池里的旧按钮）：下一轮布局再放。
        return;
    }

    CGFloat side = MAX(CGRectGetWidth(icon.bounds), CGRectGetHeight(icon.bounds)) + kDKInteractionGlassPad * 2.0;
    side = MAX(side, kDKInteractionGlassMinDiameter);
    CGRect frame = CGRectMake(CGRectGetMidX(icon.frame) - side / 2.0,
                              CGRectGetMidY(icon.frame) - side / 2.0,
                              side, side);

    NSInteger token = DKIGStyleToken(button);
    UIVisualEffectView *glass = objc_getAssociatedObject(button, &kDKInteractionGlassViewKey);
    BOOL tokenChanged = !glass || [objc_getAssociatedObject(button, &kDKInteractionGlassStyleKey) integerValue] != token;

    if (tokenChanged) {
        if (glass) [glass removeFromSuperview];
        DKGlassFlexView *view = [[DKGlassFlexView alloc] initWithEffect:DKIGMakeEffect(button.traitCollection.userInterfaceStyle)];
        view.userInteractionEnabled = NO;      // 触摸留给按钮自己，玻璃只负责画
        view.flexSourceView = button;          // 按钮上的触摸驱动这块玻璃的按下动效
        view.clipsToBounds = YES;
        view.layer.cornerCurve = kCACornerCurveContinuous;
        [button insertSubview:view atIndex:0];
        objc_setAssociatedObject(button, &kDKInteractionGlassViewKey, view, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(button, &kDKInteractionGlassStyleKey, @(token), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        glass = view;
    }

    if (fabs(glass.layer.cornerRadius - side / 2.0) > 0.01) glass.layer.cornerRadius = side / 2.0;
    if (!CGRectEqualToRect(glass.frame, frame)) glass.frame = frame;
}

static void DKIGTeardown(AWEElementStackView *stack) {
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    DKIGCollectViews(stack, @"AWEFeedVideoButton", buttons);
    for (UIView *button in buttons) DKIGRemoveButton(button);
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
        for (UIView *button in buttons) DKIGApplyButton(button);
    }
}

void DKInteractionGlassRefresh(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ DKInteractionGlassRefresh(); });
        return;
    }
    for (AWEElementStackView *stack in gDKInteractionGlassStacks.allObjects) {
        // 关掉时先把玻璃撤了，再让抖音重排一次，图标回到原位。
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
            NSMutableArray<UIView *> *buttons = [NSMutableArray array];
            DKIGCollectViews(stack, @"AWEFeedVideoButton", buttons);
            NSUInteger dressed = 0;
            for (UIView *button in buttons) {
                if (objc_getAssociatedObject(button, &kDKInteractionGlassViewKey)) dressed++;
            }
            [out appendFormat:@"  %@ frame=%@ 按钮=%lu 已垫玻璃=%lu\n",
                NSStringFromClass(stack.class), NSStringFromCGRect(stack.frame),
                (unsigned long)buttons.count, (unsigned long)dressed];
        }
    }
    return out;
}

#pragma mark - 设置项注册

%ctor {
    DKSettingsRegister(DKKeyInteractionGlass, ^AWESettingItemModel *{
        AWESettingItemModel *item = DKMakeGlassChoice(DKKeyInteractionGlass, DKKeyInteractionGlassClear,
                                                      @"互动栏玻璃圆钮", ^{
            DKInteractionGlassRefresh();
        });
        return DKSettingsWithInfo(item,
            @"给视频右侧的点赞、评论、收藏、分享按钮垫上与底栏同口径的液态玻璃圆钮。"
            @"模糊玻璃＝系统 Regular；清透玻璃＝Clear，露出更多背后画面。"
            @"头像、听音乐组件与左侧昵称区不受影响。");
    });
}
