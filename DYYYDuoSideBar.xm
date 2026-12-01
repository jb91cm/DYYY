// DYYYDuoSideBar.xm
// Duo 官方侧边栏桥接：让 iOS 27.1 系统的官方 Duo 玻璃侧栏真正显示抖音的标签页
// 原理：抖音的 AWENormalModeTabBar 是自定义 UIView，不是标准 UITabBar，
// 系统认不出来，所以官方侧栏是空的。这里建一个隐藏的 UITabBarController，
// 它的 UITabBarItem 从抖音原底栏按钮实时复制图标/角标，系统检测到这个
// UITabBarController 后会把它的标签页填进官方 Duo 侧栏。点官方侧栏时，
// 通过 UITabBarControllerDelegate 转发给抖音原底栏按钮。
// 同时把原底栏 hidden=YES，让视频画面扩展到底部，消除底部黑条，
// 点赞/收藏/作者标题等视频 UI 跟着回到正确位置。展开、合上都生效。

#import "AwemeHeaders.h"
#import "DYYYUtils.h"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

static NSString *const kDuoSideBarKey = @"DYYYDuoSideBar";

static BOOL DuoEnabled(void) {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kDuoSideBarKey];
}

static UIWindow *DuoKeyWindow(void) {
    return [DYYYUtils getActiveWindow];
}

static BOOL DuoShouldShow(void) {
    if (!DuoEnabled()) return NO;
    UIWindow *w = DuoKeyWindow();
    if (!w) return NO;
    return YES;
}

// 递归查找某类的所有 view
static void DuoFindViews(UIView *view, Class cls, NSMutableArray *out) {
    if (!view || !cls) return;
    if ([view isKindOfClass:cls]) [out addObject:view];
    for (UIView *s in view.subviews) DuoFindViews(s, cls, out);
}

static UIView *DuoFindTabBar(void) {
    UIWindow *w = DuoKeyWindow();
    if (!w) return nil;
    Class cls = NSClassFromString(@"AWENormalModeTabBar");
    if (!cls) return nil;
    NSMutableArray *arr = [NSMutableArray array];
    DuoFindViews(w, cls, arr);
    return arr.firstObject;
}

// 取原底栏按钮（普通 tab + 号按钮），按 x 排序，跳过被隐藏的
static NSArray<UIButton *> *DuoSortedSourceButtons(UIView *tabBar) {
    if (!tabBar) return @[];
    Class g = NSClassFromString(@"AWENormalModeTabBarGeneralButton");
    Class p = NSClassFromString(@"AWENormalModeTabBarGeneralPlusButton");
    NSMutableArray *all = [NSMutableArray array];
    if (g) DuoFindViews(tabBar, g, all);
    if (p) DuoFindViews(tabBar, p, all);
    NSMutableArray *arr = [NSMutableArray array];
    for (UIView *v in all) {
        if (![v isKindOfClass:[UIButton class]]) continue;
        if (v.hidden) continue;
        [arr addObject:(UIButton *)v];
    }
    [arr sortUsingComparator:^NSComparisonResult(UIButton *a, UIButton *b) {
        CGPoint ca = [a.superview convertPoint:a.center toView:tabBar];
        CGPoint cb = [b.superview convertPoint:b.center toView:tabBar];
        return [@(ca.x) compare:@(cb.x)];
    }];
    return arr;
}

// 在 view 子树里找第一个有文字的 UILabel
static NSString *DuoLabelTextInView(UIView *view) {
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)view).text;
        if (t.length) return t;
    }
    for (UIView *s in view.subviews) {
        NSString *t = DuoLabelTextInView(s);
        if (t.length) return t;
    }
    return nil;
}

// 角标：DUXBadge -> 按 x 就近匹配到按钮 index，返回 index->文字（无文字则为空串表示红点）
static NSDictionary<NSNumber *, NSString *> *DuoBadgeMapForTabBar(UIView *tabBar, NSArray<UIButton *> *buttons) {
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    if (!tabBar || buttons.count == 0) return map;
    Class badgeCls = NSClassFromString(@"DUXBadge");
    if (!badgeCls) return map;
    NSMutableArray *badges = [NSMutableArray array];
    DuoFindViews(tabBar, badgeCls, badges);
    for (UIView *badge in badges) {
        if (badge.hidden) continue;
        CGPoint c = [badge.superview convertPoint:badge.center toView:tabBar];
        NSInteger best = -1;
        CGFloat bestDist = CGFLOAT_MAX;
        for (NSInteger i = 0; i < (NSInteger)buttons.count; i++) {
            UIButton *btn = buttons[i];
            CGPoint bc = [btn.superview convertPoint:btn.center toView:tabBar];
            CGFloat d = fabs(bc.x - c.x);
            if (d < bestDist) {
                bestDist = d;
                best = i;
            }
        }
        if (best >= 0 && bestDist < 60) {
            NSString *t = DuoLabelTextInView(badge);
            map[@(best)] = t ?: @"";
        }
    }
    return map;
}

#pragma mark - Bridge delegate

@interface DYYYDuoBridgeDelegate : NSObject <UITabBarControllerDelegate>
@end

@implementation DYYYDuoBridgeDelegate

- (void)tabBarController:(UITabBarController *)tabBarController didSelectViewController:(UIViewController *)viewController {
    NSInteger idx = [tabBarController.viewControllers indexOfObject:viewController];
    if (idx == NSNotFound) return;
    UIView *tabBar = DuoFindTabBar();
    NSArray<UIButton *> *src = DuoSortedSourceButtons(tabBar);
    if (idx >= 0 && idx < (NSInteger)src.count) {
        UIButton *srcBtn = src[idx];
        [srcBtn sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
}

@end

#pragma mark - Bridge manager

static UITabBarController *gBridgeTBC = nil;
static DYYYDuoBridgeDelegate *gBridgeDelegate = nil;
static NSTimer *gSyncTimer = nil;
static BOOL gDuoWasOn = NO;

static void DuoSyncTick(void) {
    if (!DuoShouldShow()) {
        if (gDuoWasOn) {
            gDuoWasOn = NO;
            UIView *tabBar = DuoFindTabBar();
            if (tabBar) {
                tabBar.hidden = NO;
                tabBar.alpha = 1;
                tabBar.userInteractionEnabled = YES;
            }
            if (gBridgeTBC) {
                gBridgeTBC.view.hidden = YES;
            }
            [gSyncTimer invalidate];
            gSyncTimer = nil;
        }
        return;
    }
    gDuoWasOn = YES;
    UIWindow *window = DuoKeyWindow();
    UIView *tabBar = DuoFindTabBar();
    if (!window || !tabBar) return;
    // 抖音自己把底栏藏了（比如进了二级页面），桥接也跟着停
    if (tabBar.hidden && tabBar.alpha == 1) {
        // 抖音自己藏的（不是我们藏的），不干预
        return;
    }

    NSArray<UIButton *> *src = DuoSortedSourceButtons(tabBar);
    if (src.count == 0) return;

    UIViewController *rootVC = window.rootViewController;
    if (!rootVC) return;

    // 创建桥接 UITabBarController（只建一次）
    if (!gBridgeTBC) {
        gBridgeTBC = [[UITabBarController alloc] init];
        gBridgeDelegate = [[DYYYDuoBridgeDelegate alloc] init];
        gBridgeTBC.delegate = gBridgeDelegate;
        // 视图藏起来，不显示重复的底栏，但控制器层级要让系统检测到
        gBridgeTBC.view.frame = CGRectZero;
        gBridgeTBC.view.hidden = YES;
        [rootVC addChildViewController:gBridgeTBC];
        [rootVC.view addSubview:gBridgeTBC.view];
        [gBridgeTBC didMoveToParentViewController:rootVC];
    }
    gBridgeTBC.view.hidden = YES;

    // 按原底栏按钮数重建桥接的 viewControllers（只在数量变时重建）
    if (gBridgeTBC.viewControllers.count != src.count) {
        NSMutableArray *vcs = [NSMutableArray array];
        for (NSInteger i = 0; i < (NSInteger)src.count; i++) {
            UIViewController *vc = [[UIViewController alloc] init];
            vc.view.backgroundColor = [UIColor clearColor];
            [vcs addObject:vc];
        }
        gBridgeTBC.viewControllers = vcs;
    }

    // 同步图标、标题、角标、选中态
    NSDictionary<NSNumber *, NSString *> *badgeMap = DuoBadgeMapForTabBar(tabBar, src);
    for (NSInteger i = 0; i < (NSInteger)src.count && i < (NSInteger)gBridgeTBC.viewControllers.count; i++) {
        UIButton *srcBtn = src[i];
        UIViewController *vc = gBridgeTBC.viewControllers[i];
        UIImage *img = srcBtn.currentImage ?: srcBtn.imageView.image;
        NSString *title = srcBtn.accessibilityLabel ?: @"";
        // 只在图标或标题变了时才更新，避免反复刷新
        if (img && vc.tabBarItem.image != img) {
            vc.tabBarItem.image = [img imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
        }
        if (![vc.tabBarItem.title isEqualToString:title]) {
            vc.tabBarItem.title = title;
        }
        NSString *badge = badgeMap[@(i)];
        NSString *badgeValue = nil;
        if (badge) {
            badgeValue = badge.length ? badge : @"";
            // 空串在 UITabBarItem 里显示为红点需要设为 @" "，这里用数字或空
            if (badge.length == 0) badgeValue = @"";
        }
        if ((vc.tabBarItem.badgeValue == nil) != (badgeValue == nil) ||
            (badgeValue && ![vc.tabBarItem.badgeValue isEqualToString:badgeValue])) {
            vc.tabBarItem.badgeValue = badgeValue;
        }
        @try {
            NSNumber *st = [srcBtn valueForKey:@"status"];
            if (st && [st integerValue] == 2 && gBridgeTBC.selectedIndex != i) {
                gBridgeTBC.selectedIndex = i;
            }
        } @catch (__unused NSException *e) {
        }
    }

    // 藏住原底栏，让视频扩展到底部，消除黑条
    // 用 hidden=YES（而不是只改 alpha），触发抖音布局重算，视频画面铺满全屏，
    // 点赞/收藏/作者标题等视频 UI 回到正确位置
    if (!tabBar.hidden) {
        tabBar.hidden = YES;
        [tabBar.superview setNeedsLayout];
        [tabBar.superview layoutIfNeeded];
    }
    tabBar.alpha = 0;
    tabBar.userInteractionEnabled = NO;
}

static void DuoEnsureTimer(void) {
    if (!gSyncTimer) {
        gSyncTimer = [NSTimer scheduledTimerWithTimeInterval:0.4
                                                      target:[DYYYDuoBridgeDelegate class]
                                                    selector:@selector(duoTimerFired)
                                                    userInfo:nil
                                                     repeats:YES];
    }
}

@interface DYYYDuoBridgeDelegate (Timer)
+ (void)duoTimerFired;
@end

@implementation DYYYDuoBridgeDelegate (Timer)
+ (void)duoTimerFired {
    DuoSyncTick();
}
@end

#pragma mark - Hooks

%hook AWENormalModeTabBar

- (void)layoutSubviews {
    %orig;
    if (DuoShouldShow()) {
        DuoEnsureTimer();
        DuoSyncTick();
    } else if (gDuoWasOn) {
        gDuoWasOn = NO;
        self.hidden = NO;
        self.alpha = 1;
        self.userInteractionEnabled = YES;
        if (gBridgeTBC) gBridgeTBC.view.hidden = YES;
        [gSyncTimer invalidate];
        gSyncTimer = nil;
    }
}

%end
