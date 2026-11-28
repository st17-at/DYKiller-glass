//
//  DKEdgeFade.h
//  DYKiller
//
//  私信列表 / 会话页的上下模糊过渡：列表贴到导航栏或输入栏时，边缘用渐变模糊过渡，而不是硬切。
//

#ifndef DKEdgeFade_h
#define DKEdgeFade_h

#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 上下模糊过渡是否开启（默认开）。
BOOL DKEdgeFadeEnabled(void);

/// 按表格当前几何同步两条过渡带；系统自带边缘效果已经生效的那一侧不重复加。
void DKEdgeFadeSync(UIScrollView *table);

/// 过渡带的状态，供探针输出。
NSString *DKEdgeFadeStatus(void);

#ifdef __cplusplus
}
#endif

#endif /* DKEdgeFade_h */
