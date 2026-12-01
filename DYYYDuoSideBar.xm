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
#import <objc/runtime.h>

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
    // 先按类名找（41.2.0 结构）
    Class cls = NSClassFromString(@"AWENormalModeTabBar");
    if (cls) {
        NSMutableArray *arr = [NSMutableArray array];
        DuoFindViews(w, cls, arr);
        if (arr.firstObject) return arr.firstObject;
    }
    // 类名变了（41.3.0 可能改名）：按无障碍标签找底栏按钮，再取它们的公共父视图
    NSArray *btns = DuoSortedSourceButtons(nil);
    if (btns.count >= 3) {
        UIView *common = ((UIView *)btns[0]).superview;
        while (common && common != w) {
            BOOL allInside = YES;
            for (UIButton *b in btns) {
                if (![b isDescendantOfView:common]) { allInside = NO; break; }
            }
            if (allInside) return common;
            common = common.superview;
        }
    }
    return nil;
}

// 底栏按钮的无障碍标签（按 41.2.0 的 accessibilityLabel）
static BOOL DuoIsTabLabel(NSString *label) {
    if (!label) return NO;
    NSArray *labels = @[@"首页", @"朋友", @"消息", @"商城", @"我"];
    return [labels containsObject:label];
}

// 取原底栏按钮（普通 tab + 号按钮），按 x 排序
static NSArray<UIButton *> *DuoSortedSourceButtons(UIView *tabBar) {
    NSMutableArray *arr = [NSMutableArray array];
    // 先按类名找（41.2.0 结构）
    if (tabBar) {
        Class g = NSClassFromString(@"AWENormalModeTabBarGeneralButton");
        Class p = NSClassFromString(@"AWENormalModeTabBarGeneralPlusButton");
        NSMutableArray *all = [NSMutableArray array];
        if (g) DuoFindViews(tabBar, g, all);
        if (p) DuoFindViews(tabBar, p, all);
        for (UIView *v in all) {
            if (![v isKindOfClass:[UIButton class]]) continue;
            [arr addObject:(UIButton *)v];
        }
    }
    // 类名找不到或数量不对：按无障碍标签在全窗口找（41.3.0 改名也能工作）
    if (arr.count < 3) {
        UIWindow *w = DuoKeyWindow();
        if (w) {
            NSMutableArray *allBtns = [NSMutableArray array];
            DuoCollectViews(w, [UIButton class], allBtns);
            NSMutableArray *labelBtns = [NSMutableArray array];
            for (UIButton *b in allBtns) {
                if (DuoIsTabLabel(b.accessibilityLabel)) [labelBtns addObject:b];
            }
            if (labelBtns.count >= 3) {
                [arr removeAllObjects];
                [arr addObjectsFromArray:labelBtns];
            }
        }
    }
    // 按 x 排序；tabBar 为 nil 时用窗口坐标
    UIView *ref = tabBar ?: DuoKeyWindow();
    [arr sortUsingComparator:^NSComparisonResult(UIButton *a, UIButton *b) {
        CGPoint ca = [a.superview convertPoint:a.center toView:ref];
        CGPoint cb = [b.superview convertPoint:b.center toView:ref];
        return [@(ca.x) compare:@(cb.x)];
    }];
    // 加号按钮（没有 tab 标签的）移到最后，即侧栏最下面
    NSMutableArray *tabs = [NSMutableArray array];
    NSMutableArray *others = [NSMutableArray array];
    for (UIButton *b in arr) {
        if (DuoIsTabLabel(b.accessibilityLabel)) [tabs addObject:b];
        else [others addObject:b];
    }
    [tabs addObjectsFromArray:others];
    return tabs;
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

#pragma mark - Position adjustment (左右上下可调）

static const void *kDuoOrigCenterKey = &kDuoOrigCenterKey;

static double DuoOffsetForKey(NSString *key, double defValue) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)v;
        if (s.length == 0) return defValue;
        return [s doubleValue];
    }
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v doubleValue];
    return defValue;
}

// 把 view 的中心移到 原始中心 + offset（用 associated object 记原始中心，避免重复累加）
static void DuoShiftView(UIView *view, CGFloat dx, CGFloat dy) {
    if (!view) return;
    NSValue *orig = objc_getAssociatedObject(view, kDuoOrigCenterKey);
    CGPoint base;
    if (orig) {
        base = [orig CGPointValue];
    } else {
        base = view.center;
        objc_setAssociatedObject(view, kDuoOrigCenterKey, [NSValue valueWithCGPoint:base], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CGPoint target = CGPointMake(base.x + dx, base.y + dy);
    if (!CGPointEqualToPoint(view.center, target)) {
        view.center = target;
    }
}

// 恢复 view 到原始中心
static void DuoRestoreView(UIView *view) {
    if (!view) return;
    NSValue *orig = objc_getAssociatedObject(view, kDuoOrigCenterKey);
    if (orig) {
        view.center = [orig CGPointValue];
    }
}

// 递归收集某类的所有 view
static void DuoCollectViews(UIView *view, Class cls, NSMutableArray *out) {
    if (!view || !cls) return;
    if ([view isKindOfClass:cls]) [out addObject:view];
    for (UIView *s in view.subviews) DuoCollectViews(s, cls, out);
}

// 调整互动按钮（点赞/评论/收藏/分享）与搜索按钮的位置
// 展开/合上各存一套偏移，按当前窗口宽度自动切换，折叠切换时重新抓原始位置，
// 所以展开调好的不会带到合上，合上调好的也不会带到展开，横竖屏都对得上
static BOOL gDuoLastWide = NO;
static BOOL gDuoLastWideSet = NO;

static void DuoClearStoredCenters(void) {
    UIWindow *window = DuoKeyWindow();
    if (!window) return;
    Class feedBtnCls = NSClassFromString(@"AWEFeedVideoButton");
    if (feedBtnCls) {
        NSMutableArray *btns = [NSMutableArray array];
        DuoCollectViews(window, feedBtnCls, btns);
        for (UIView *b in btns) objc_setAssociatedObject(b, kDuoOrigCenterKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // 兜底的通用 UIButton 也清空
    NSMutableArray *allBtns = [NSMutableArray array];
    DuoCollectViews(window, [UIButton class], allBtns);
    for (UIView *b in allBtns) objc_setAssociatedObject(b, kDuoOrigCenterKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    Class searchCls = NSClassFromString(@"AWESearchEntranceView");
    if (searchCls) {
        NSMutableArray *views = [NSMutableArray array];
        DuoCollectViews(window, searchCls, views);
        for (UIView *v in views) objc_setAssociatedObject(v, kDuoOrigCenterKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void DuoApplyPositionAdjustments(void) {
    if (!DuoShouldShow()) return;
    UIWindow *window = DuoKeyWindow();
    if (!window) return;
    BOOL isWide = window.bounds.size.width >= 700;
    // 展开/合上切换时，布局变了，原始中心失效，清空后重新抓
    if (!gDuoLastWideSet || gDuoLastWide != isWide) {
        DuoClearStoredCenters();
        gDuoLastWide = isWide;
        gDuoLastWideSet = YES;
    }
    CGFloat ix, iy, sx, sy;
    if (isWide) {
        ix = (CGFloat)DuoOffsetForKey(@"DYYYDuoInteractX", -70);
        iy = (CGFloat)DuoOffsetForKey(@"DYYYDuoInteractY", 0);
        sx = (CGFloat)DuoOffsetForKey(@"DYYYDuoSearchX", 0);
        sy = (CGFloat)DuoOffsetForKey(@"DYYYDuoSearchY", 0);
    } else {
        ix = (CGFloat)DuoOffsetForKey(@"DYYYDuoInteractXFolded", -70);
        iy = (CGFloat)DuoOffsetForKey(@"DYYYDuoInteractYFolded", 0);
        sx = (CGFloat)DuoOffsetForKey(@"DYYYDuoSearchXFolded", 0);
        sy = (CGFloat)DuoOffsetForKey(@"DYYYDuoSearchYFolded", 0);
    }

    // 互动按钮：AWEFeedVideoButton（点赞/评论/收藏/分享），找不到就用右侧中部的通用 UIButton 兜底
    Class feedBtnCls = NSClassFromString(@"AWEFeedVideoButton");
    NSMutableArray *btns = [NSMutableArray array];
    if (feedBtnCls) DuoCollectViews(window, feedBtnCls, btns);
    // 兜底：右侧中部（y 在 30%-85% 之间、x 在右 40% 内）的所有 UIButton
    NSMutableArray *allBtns = [NSMutableArray array];
    DuoCollectViews(window, [UIButton class], allBtns);
    for (UIView *b in allBtns) {
        if ([btns containsObject:b]) continue;
        CGPoint c = [b.superview convertPoint:b.center toView:window];
        CGFloat h = window.bounds.size.height;
        CGFloat w = window.bounds.size.width;
        if (c.x > w * 0.6 && c.y > h * 0.3 && c.y < h * 0.85) {
            [btns addObject:b];
        }
    }
    for (UIView *b in btns) {
        CGPoint c = [b.superview convertPoint:b.center toView:window];
        if (c.x > window.bounds.size.width * 0.6) {
            DuoShiftView(b, ix, iy);
        }
    }
    // 搜索入口：AWESearchEntranceView
    Class searchCls = NSClassFromString(@"AWESearchEntranceView");
    if (searchCls) {
        NSMutableArray *views = [NSMutableArray array];
        DuoCollectViews(window, searchCls, views);
        for (UIView *v in views) {
            DuoShiftView(v, sx, sy);
        }
    }
}

// Duo 关闭时恢复所有被移过的位置
static void DuoRestorePositions(void) {
    gDuoLastWideSet = NO;
    UIWindow *window = DuoKeyWindow();
    if (!window) return;
    Class feedBtnCls = NSClassFromString(@"AWEFeedVideoButton");
    if (feedBtnCls) {
        NSMutableArray *btns = [NSMutableArray array];
        DuoCollectViews(window, feedBtnCls, btns);
        for (UIView *b in btns) DuoRestoreView(b);
    }
    Class searchCls = NSClassFromString(@"AWESearchEntranceView");
    if (searchCls) {
        NSMutableArray *views = [NSMutableArray array];
        DuoCollectViews(window, searchCls, views);
        for (UIView *v in views) DuoRestoreView(v);
    }
}

#pragma mark - Bridge delegate

@interface DYYYDuoBridgeDelegate : NSObject <UITabBarControllerDelegate>
@end

@implementation DYYYDuoBridgeDelegate

// 拦截选择，不让系统显示空白的 dummy VC（否则点一下就黑屏），
// 改为手动转发给抖音原底栏按钮
- (BOOL)tabBarController:(UITabBarController *)tabBarController shouldSelectViewController:(UIViewController *)viewController {
    NSInteger idx = [tabBarController.viewControllers indexOfObject:viewController];
    if (idx == NSNotFound) return NO;
    UIView *tabBar = DuoFindTabBar();
    NSArray<UIButton *> *src = DuoSortedSourceButtons(tabBar);
    if (idx >= 0 && idx < (NSInteger)src.count) {
        UIButton *srcBtn = src[idx];
        [srcBtn sendActionsForControlEvents:UIControlEventTouchUpInside];
    }
    return NO;
}

- (void)tabBarController:(UITabBarController *)tabBarController didSelectViewController:(UIViewController *)viewController {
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
            DuoRestorePositions();
            [gSyncTimer invalidate];
            gSyncTimer = nil;
        }
        return;
    }
    gDuoWasOn = YES;
    DuoApplyPositionAdjustments();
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
        // 图标：多路取，currentImage / imageView / 各 state / 子视图里的 UIImageView
        UIImage *img = srcBtn.currentImage;
        if (!img) img = srcBtn.imageView.image;
        if (!img) img = [srcBtn imageForState:UIControlStateNormal];
        if (!img) img = [srcBtn imageForState:UIControlStateSelected];
        if (!img) {
            NSMutableArray *ivs = [NSMutableArray array];
            DuoCollectViews(srcBtn, [UIImageView class], ivs);
            for (UIImageView *iv in ivs) {
                if (iv.image) { img = iv.image; break; }
            }
        }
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
