//
//  DKChatBubbleGlass.xm
//  DYKiller
//
//  功能：私聊对话气泡液态玻璃。
//
//  抖音的私聊消息 cell 是 AWEIMUserMessageTableViewCell（图文链接另有一个
//  AWEIMTextLinkMessageTableViewCell），气泡本体是 cell 里一块带圆角、带底色的视图。
//  气泡的类名与层级会随版本变，所以这里不按固定类名找，而是**按形态找**：
//  带圆角、有底色、尺寸像气泡、且不是头像的那一层就是气泡。
//
//  做法：
//   1. 把气泡原有的底色记下来（首次接管时），改成透明；
//   2. 在它的父视图里、它下面一层插一个 UIGlassEffect 玻璃，frame 与圆角跟着气泡走；
//   3. 气泡内部如果还有一层铺满的 UIImageView（气泡九宫格图），一并隐藏；
//   4. 关开关时原样还回去。
//
//  只挂在 AWEIM 的私聊消息 cell 上，评论区、系统通知、会话列表一概不碰。
//

#import "DKChatBubbleGlass.h"

#import "DKGlassGuard.h"
#import "DKKeys.h"
#import "DKSettings.h"
#import "DKUtils.h"
#import "DouyinHeaders.h"

#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

// 抖音私聊消息 cell（不在 DYKiller 的公共头里，这里按运行时名字声明）。
@interface AWEIMUserMessageTableViewCell : UITableViewCell
@end
@interface AWEIMTextLinkMessageTableViewCell : UITableViewCell
@end

static char kDKBubbleGlassViewKey;
static char kDKBubbleOriginalColorKey;
static char kDKBubbleHiddenImageKey;
static char kDKBubbleDoneKey;

// 当前铺上玻璃的气泡数，写进设置项说明里，方便定位「识别不到气泡」。
static NSUInteger gDKBubbleDressed = 0;

static const CGFloat kDKBubbleMinWidth = 34.0;
static const CGFloat kDKBubbleMinHeight = 16.0;
static const CGFloat kDKBubbleMinRadius = 4.0;

BOOL DKChatBubbleGlassEnabled(void) {
    return DKGlassOSAvailable() && DKPrefBool(DKKeyChatBubbleGlass);
}

#pragma mark - 找气泡

static BOOL DKBubbleIsAvatar(UIView *view) {
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"Avatar"] || [name containsString:@"avatar"]) return YES;
    if ([name containsString:@"Header"] || [name containsString:@"Icon"]) return YES;
    return NO;
}

// 形态判定：有圆角、有底色（或底色由子视图铺出）、尺寸像气泡、不是头像。
static BOOL DKBubbleLooksLikeBubble(UIView *view) {
    if (!view || view.hidden || view.alpha < 0.5) return NO;
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"DK"]) return NO;                 // 自己的玻璃
    if (DKBubbleIsAvatar(view)) return NO;

    CGRect bounds = view.bounds;
    if (CGRectGetWidth(bounds) < kDKBubbleMinWidth) return NO;
    if (CGRectGetHeight(bounds) < kDKBubbleMinHeight) return NO;
    if (view.layer.cornerRadius < 2.0) return NO;

    if (view.backgroundColor && CGColorGetAlpha(view.backgroundColor.CGColor) > 0.15) return YES;

    // 底色由一张铺满的图（气泡九宫格）画出来的情况
    for (UIView *subview in view.subviews) {
        if (![subview isKindOfClass:UIImageView.class]) continue;
        if (CGRectGetWidth(subview.frame) >= CGRectGetWidth(bounds) * 0.8
            && CGRectGetHeight(subview.frame) >= CGRectGetHeight(bounds) * 0.8
            && ((UIImageView *)subview).image) return YES;
    }
    return NO;
}

static void DKBubbleCollectTables(UIView *root, NSMutableArray<UITableView *> *out, NSInteger depth) {
    if (!root || depth > 12) return;
    if ([root isKindOfClass:UITableView.class]) [out addObject:(UITableView *)root];
    for (UIView *subview in root.subviews) DKBubbleCollectTables(subview, out, depth + 1);
}

static void DKBubbleCollect(UIView *root, NSMutableArray<UIView *> *out, NSInteger depth) {
    if (!root || depth > 6) return;
    if (DKBubbleLooksLikeBubble(root)) {
        [out addObject:root];
        return;                         // 气泡内部不再往里找
    }
    for (UIView *subview in root.subviews) DKBubbleCollect(subview, out, depth + 1);
}

#pragma mark - 玻璃

static UIGlassEffect *DKBubbleMakeEffect(UIView *host) API_AVAILABLE(ios(26.0)) {
    BOOL clear = DKPrefBool(DKKeyChatBubbleGlassClear);
    UIGlassEffect *effect = [UIGlassEffect effectWithStyle:
        clear ? UIGlassEffectStyleClear : UIGlassEffectStyleRegular];
    if (clear) effect.tintColor = DKGlassTintForStyle(host.traitCollection.userInterfaceStyle);
    effect.interactive = NO;            // 气泡不跟着手指，交给 cell 自己的点按
    return effect;
}

static void DKBubbleRestore(UIView *bubble) {
    UIView *glass = objc_getAssociatedObject(bubble, &kDKBubbleGlassViewKey);
    if (glass) {
        [glass removeFromSuperview];
        if (gDKBubbleDressed) gDKBubbleDressed--;
        objc_setAssociatedObject(bubble, &kDKBubbleGlassViewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIColor *original = objc_getAssociatedObject(bubble, &kDKBubbleOriginalColorKey);
    if (original) {
        bubble.backgroundColor = (original == (id)NSNull.null) ? nil : original;
        objc_setAssociatedObject(bubble, &kDKBubbleOriginalColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSArray<UIView *> *hidden = objc_getAssociatedObject(bubble, &kDKBubbleHiddenImageKey);
    for (UIView *view in hidden) view.hidden = NO;
    objc_setAssociatedObject(bubble, &kDKBubbleHiddenImageKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(bubble, &kDKBubbleDoneKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void DKBubbleDress(UIView *bubble) API_AVAILABLE(ios(26.0)) {
    UIView *parent = bubble.superview;
    if (!parent) return;

    // 首次接管：记下气原本的样子
    if (!objc_getAssociatedObject(bubble, &kDKBubbleOriginalColorKey)) {
        UIColor *color = bubble.backgroundColor;
        objc_setAssociatedObject(bubble, &kDKBubbleOriginalColorKey,
                                 color ? (id)color : (id)NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (!objc_getAssociatedObject(bubble, &kDKBubbleHiddenImageKey)) {
        NSMutableArray<UIView *> *hidden = [NSMutableArray array];
        for (UIView *subview in bubble.subviews) {
            if (![subview isKindOfClass:UIImageView.class]) continue;
            if (CGRectGetWidth(subview.frame) >= CGRectGetWidth(bubble.bounds) * 0.8
                && CGRectGetHeight(subview.frame) >= CGRectGetHeight(bubble.bounds) * 0.8
                && ((UIImageView *)subview).image) {
                subview.hidden = YES;
                [hidden addObject:subview];
            }
        }
        objc_setAssociatedObject(bubble, &kDKBubbleHiddenImageKey, hidden, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    bubble.backgroundColor = UIColor.clearColor;

    UIVisualEffectView *glass = objc_getAssociatedObject(bubble, &kDKBubbleGlassViewKey);
    if (!glass) {
        glass = [[UIVisualEffectView alloc] initWithEffect:DKBubbleMakeEffect(bubble)];
        glass.userInteractionEnabled = NO;
        glass.clipsToBounds = YES;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        objc_setAssociatedObject(bubble, &kDKBubbleGlassViewKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        gDKBubbleDressed++;
    }

    glass.layer.cornerRadius = bubble.layer.cornerRadius;
    glass.layer.maskedCorners = bubble.layer.maskedCorners;
    if (!CGRectEqualToRect(glass.frame, bubble.frame)) glass.frame = bubble.frame;

    if (glass.superview != parent) {
        [glass removeFromSuperview];
        NSUInteger index = [parent.subviews indexOfObjectIdenticalTo:bubble];
        [parent insertSubview:glass atIndex:(index == NSNotFound ? 0 : index)];
    } else {
        NSUInteger index = [parent.subviews indexOfObjectIdenticalTo:bubble];
        NSUInteger current = [parent.subviews indexOfObjectIdenticalTo:glass];
        if (index != NSNotFound && current != NSNotFound && current > index) {
            [parent insertSubview:glass atIndex:index];
        }
    }
}

#pragma mark - 对外

void DKChatBubbleGlassApplyCell(UITableViewCell *cell) {
    if (!cell) return;

    NSMutableArray<UIView *> *bubbles = [NSMutableArray array];
    DKBubbleCollect(cell.contentView, bubbles, 0);
    if (bubbles.count == 0) DKBubbleCollect(cell, bubbles, 0);

    BOOL wanted = DKChatBubbleGlassEnabled();
    for (UIView *bubble in bubbles) {
        if (!wanted) {
            DKBubbleRestore(bubble);
            continue;
        }
        if (@available(iOS 26.0, *)) DKBubbleDress(bubble);
    }
}

void DKChatBubbleGlassRefresh(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ DKChatBubbleGlassRefresh(); });
        return;
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            NSMutableArray<UITableView *> *tables = [NSMutableArray array];
            DKBubbleCollectTables(window, tables, 0);
            for (UITableView *table in tables) {
                for (UITableViewCell *cell in table.visibleCells) DKChatBubbleGlassApplyCell(cell);
            }
        }
    }
}

NSString *DKChatBubbleGlassStatus(void) {
    return [NSString stringWithFormat:@"开关=%d 系统可用=%d 已识别气泡=%lu",
            DKPrefBool(DKKeyChatBubbleGlass), DKGlassOSAvailable(), (unsigned long)gDKBubbleDressed];
}

#pragma mark - Hook

%group DKChatBubbleGlassHooks

%hook AWEIMUserMessageTableViewCell
- (void)layoutSubviews { %orig; DKChatBubbleGlassApplyCell(self); }
%end

%hook AWEIMTextLinkMessageTableViewCell
- (void)layoutSubviews { %orig; DKChatBubbleGlassApplyCell(self); }
%end

%end

%ctor {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if ([d objectForKey:DKKeyChatBubbleGlass] == nil) {
        [d setBool:YES forKey:DKKeyChatBubbleGlass];
        [d setBool:NO forKey:DKKeyChatBubbleGlassClear];
        [d synchronize];
    }

    DKSettingsRegister(DKKeyChatBubbleGlass, ^AWESettingItemModel *{
        AWESettingItemModel *item = DKMakeGlassChoice(DKKeyChatBubbleGlass, DKKeyChatBubbleGlassClear,
                                                      @"私聊气泡玻璃", ^{
            DKChatBubbleGlassRefresh();
        });
        return DKSettingsWithInfo(item,
            [NSString stringWithFormat:@"把私聊对话里的消息气泡换成系统液态玻璃。"
             @"气泡原有的底色会被去掉，文字、表情、图片消息、语音条与表态都不受影响。\n当前：%@",
             DKChatBubbleGlassStatus()]);
    });

    if (DKGlassOSAvailable()) {
        %init(DKChatBubbleGlassHooks);
    }
}
