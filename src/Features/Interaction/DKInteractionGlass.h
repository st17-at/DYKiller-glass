//
//  DKInteractionGlass.h
//  DYKiller
//
//  右侧互动栏液态玻璃：点赞、评论、收藏、分享按钮底下垫一层与底栏同口径的玻璃圆钮。
//

#ifndef DKInteractionGlass_h
#define DKInteractionGlass_h

#import <UIKit/UIKit.h>

@class AWEElementStackView;

#ifdef __cplusplus
extern "C" {
#endif

/// 互动栏玻璃是否生效：系统支持（iOS 26+）且开关打开。
BOOL DKInteractionGlassEnabled(void);

/// 右侧互动栈布局后应用玻璃；不是右侧栈时直接返回。由元素栈的统一布局入口调用。
void DKInteractionGlassApplyStack(AWEElementStackView *stack);

/// 设置改变后立即刷新当前页面上的右侧互动栈。
void DKInteractionGlassRefresh(void);

/// 当前可见右侧互动栈的玻璃状态，供调试探针使用。
NSString *DKInteractionGlassStatus(void);

#ifdef __cplusplus
}
#endif

#endif /* DKInteractionGlass_h */
