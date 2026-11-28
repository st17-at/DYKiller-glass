//
//  DKEdgeFadeHooks.xm
//  DYKiller
//
//  消息列表 / 会话页的表格布局入口。
//
//  两个页面共用 AWEIMMessageListViewController（会话页把它作为子控制器嵌在
//  AWEIMMessageBaseViewController 里），所以一处 hook 覆盖「消息」页和「私信」页。
//

#import "DKEdgeFade.h"

#import "DKKeys.h"
#import "DKSettings.h"
#import "DouyinHeaders.h"

%group DKEdgeFadeHooks

%hook AWEIMMessageListViewController

- (void)viewDidLayoutSubviews {
    %orig;
    DKEdgeFadeSync(self.tableView);
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    DKEdgeFadeSync(self.tableView);
}

%end

%end

%ctor {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    // 默认开：他要的就是「消息页上下都有过渡、私信页下面补上」，装完即可见。
    if ([defaults objectForKey:DKKeyEdgeFade] == nil) {
        [defaults setBool:YES forKey:DKKeyEdgeFade];
        [defaults synchronize];
    }

    DKSettingsRegister(DKKeyEdgeFade, ^AWESettingItemModel *{
        return DKMakeSwitch(DKKeyEdgeFade, @"消息/私信 上下模糊过渡",
            @"消息列表与会话页贴近导航栏、输入栏的两条边用渐变模糊过渡，不再硬切。"
            @"系统自带边缘效果（iOS 26 的滚动边缘效果）已经生效的那一侧不会重复叠加。");
    });

    %init(DKEdgeFadeHooks);
}
