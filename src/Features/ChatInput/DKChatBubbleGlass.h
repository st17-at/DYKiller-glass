//
//  DKChatBubbleGlass.h
//  DYKiller
//
//  私聊对话气泡液态玻璃：把消息气泡的实心底色换成系统液态玻璃。
//

#ifndef DKChatBubbleGlass_h
#define DKChatBubbleGlass_h

#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

/// 气泡玻璃是否生效：系统支持（iOS 26+）且开关打开。
BOOL DKChatBubbleGlassEnabled(void);

/// 给一个消息 cell 里的气泡铺/撤玻璃。
void DKChatBubbleGlassApplyCell(UITableViewCell *cell);

/// 设置改变后立刻作用到屏幕上的现有气泡。
void DKChatBubbleGlassRefresh(void);

/// 状态，供探针输出。
NSString *DKChatBubbleGlassStatus(void);

#ifdef __cplusplus
}
#endif

#endif /* DKChatBubbleGlass_h */
