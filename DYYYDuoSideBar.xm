// DYYYDuoSideBar.xm
// Duo 侧边液态玻璃标签栏：把抖音底部栏变成 iPhone Duo 右侧竖向液态玻璃栏
// 构建触发：启用 fork 工作流后的第一次编译
// 重试：第 1 次运行因 GitHub macOS 机器满了没接单，重新触发
// 重试：第 2 次运行同样没接单（排队 15 分钟后被取消），再试一次，这次排队等久一点
// 原理：隐藏原生的 AWENormalModeTabBar（alpha=0 + 禁触摸），在 keyWindow 右侧
// 放一个竖向毛玻璃胶囊栏，图标复用原按钮的 currentImage，点击转发给原按钮，
// 选中态（status==2）与角标（DUXBadge）实时同步。仅在宽屏（>=700pt，即 Duo 展开）生效。

#import "AwemeHeaders.h"
#import "DYYYUtils.h"
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

static NSString *const kDuoSideBarKey = @"DYYYDuoSideBar";
static const CGFloat kDuoBarWidth = 58.0;
static const CGFloat kDuoBtnSize = 44.0;
static const CGFloat kDuoBarPad = 10.0;
static const CGFloat kDuoWideMin = 700.0;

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
    return w.bounds.size.width >= kDuoWideMin;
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
static NSDictionary<NSNumber *, NSString *> *DuoBadgeMapForTabBar(UIView *)tabBar
                                                  buttons:(NSArray<UIButton *> *)buttons {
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

#pragma mark - Side bar view

@interface DYYYDuoSideBarView : UIView
@property (nonatomic, strong) UIVisualEffectView *glassView;
@property (nonatomic, strong) NSMutableArray<UIButton *> *buttons;
@property (nonatomic, strong) NSMutableArray<UIView *> *selectedBgs;
@property (nonatomic, strong) NSMutableArray<UILabel *> *badgeLabels;
- (void)rebuildWithSourceButtons:(NSArray<UIButton *> *)src;
- (void)syncWithSourceButtons:(NSArray<UIButton *> *)src
                       tabBar:(UIView *)tabBar;
- (void)layoutInWindow:(UIWindow *)window;
@end

@implementation DYYYDuoSideBarView

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.backgroundColor = [UIColor clearColor];
        self.layer.masksToBounds = NO;
        self.layer.shadowColor = [UIColor blackColor].CGColor;
        self.layer.shadowOpacity = 0.25;
        self.layer.shadowRadius = 12;
        self.layer.shadowOffset = CGSizeMake(0, 4);

        UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
        _glassView = [[UIVisualEffectView alloc] initWithEffect:blur];
        _glassView.layer.cornerRadius = kDuoBarWidth / 2;
        _glassView.layer.masksToBounds = YES;
        _glassView.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.25].CGColor;
        _glassView.layer.borderWidth = 0.5;
        [self addSubview:_glassView];

        _buttons = [NSMutableArray array];
        _selectedBgs = [NSMutableArray array];
        _badgeLabels = [NSMutableArray array];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.layer.cornerRadius = kDuoBarWidth / 2;
    _glassView.frame = self.bounds;
    _glassView.layer.cornerRadius = kDuoBarWidth / 2;
}

- (void)layoutInWindow:(UIWindow *)window {
    CGFloat h = kDuoBarPad * 2 + (CGFloat)self.buttons.count * kDuoBtnSize;
    CGFloat x = window.bounds.size.width - kDuoBarWidth - 10;
    CGFloat y = (window.bounds.size.height - h) / 2;
    if (y < 0) y = 0;
    self.frame = CGRectMake(x, y, kDuoBarWidth, h);
    [self setNeedsLayout];
}

- (void)rebuildWithSourceButtons:(NSArray<UIButton *> *)src {
    for (UIButton *b in self.buttons) [b removeFromSuperview];
    [self.buttons removeAllObjects];
    [self.selectedBgs removeAllObjects];
    [self.badgeLabels removeAllObjects];
    for (NSInteger i = 0; i < (NSInteger)src.count; i++) {
        UIButton *srcBtn = src[i];
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = i;
        btn.frame = CGRectMake((kDuoBarWidth - kDuoBtnSize) / 2,
                               kDuoBarPad + i * kDuoBtnSize,
                               kDuoBtnSize, kDuoBtnSize);
        btn.layer.cornerRadius = kDuoBtnSize / 2;
        btn.clipsToBounds = YES;
        UIImage *img = srcBtn.currentImage ?: srcBtn.imageView.image;
        if (img) [btn setImage:img forState:UIControlStateNormal];
        [btn addTarget:self
                      action:@selector(sideButtonTapped:)
            forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:btn];
        [self.buttons addObject:btn];

        UIView *selBg = [[UIView alloc] initWithFrame:btn.bounds];
        selBg.backgroundColor = [UIColor colorWithWhite:1 alpha:0.22];
        selBg.layer.cornerRadius = kDuoBtnSize / 2;
        selBg.userInteractionEnabled = NO;
        selBg.hidden = YES;
        [btn insertSubview:selBg atIndex:0];
        [self.selectedBgs addObject:selBg];

        UILabel *badge = [[UILabel alloc] initWithFrame:CGRectMake(kDuoBtnSize - 16, 0, 18, 18)];
        badge.backgroundColor = [UIColor systemRedColor];
        badge.textColor = [UIColor whiteColor];
        badge.font = [UIFont boldSystemFontOfSize:11];
        badge.textAlignment = NSTextAlignmentCenter;
        badge.layer.cornerRadius = 9;
        badge.clipsToBounds = YES;
        badge.hidden = YES;
        badge.userInteractionEnabled = NO;
        [btn addSubview:badge];
        [self.badgeLabels addObject:badge];
    }
    [self setNeedsLayout];
}

- (void)syncWithSourceButtons:(NSArray<UIButton *> *)src
                       tabBar:(UIView *)tabBar {
    if (src.count != self.buttons.count) {
        [self rebuildWithSourceButtons:src];
    }
    NSDictionary<NSNumber *, NSString *> *badgeMap = DuoBadgeMapForTabBar(tabBar, src);
    for (NSInteger i = 0; i < (NSInteger)src.count && i < (NSInteger)self.buttons.count; i++) {
        UIButton *srcBtn = src[i];
        UIButton *btn = self.buttons[i];
        @try {
            UIImage *img = srcBtn.currentImage ?: srcBtn.imageView.image;
            if (img) [btn setImage:img forState:UIControlStateNormal];
            NSNumber *st = [srcBtn valueForKey:@"status"];
            BOOL selected = st && [st integerValue] == 2;
            self.selectedBgs[i].hidden = !selected;
        } @catch (__unused NSException *e) {
        }
        UILabel *badge = self.badgeLabels[i];
        NSString *text = badgeMap[@(i)];
        if (text) {
            badge.hidden = NO;
            badge.text = text;
            if (text.length == 0) {
                // 只有红点没有数字
                badge.frame = CGRectMake(kDuoBtnSize - 12, 4, 10, 10);
                badge.layer.cornerRadius = 5;
            } else {
                CGFloat w = text.length > 1 ? 24 : 18;
                badge.frame = CGRectMake(kDuoBtnSize - w + 4, 0, w, 18);
                badge.layer.cornerRadius = 9;
            }
        } else {
            badge.hidden = YES;
        }
    }
}

- (void)sideButtonTapped:(UIButton *)sender {
    UIView *tabBar = DuoFindTabBar();
    NSArray<UIButton *> *src = DuoSortedSourceButtons(tabBar);
    NSInteger idx = sender.tag;
    if (idx >= 0 && idx < (NSInteger)src.count) {
        UIButton *srcBtn = src[idx];
        [srcBtn sendActionsForControlEvents:UIControlEventTouchUpInside];
        // 立即同步一次选中态
        [self syncWithSourceButtons:src tabBar:tabBar];
    }
}

@end

#pragma mark - Manager

// 定时器回调（前向声明，避免编译器警告）
@interface DYYYDuoSideBarView (Timer)
+ (void)duoTimerFired;
@end

static DYYYDuoSideBarView *gSideBar = nil;
static NSTimer *gSyncTimer = nil;
static BOOL gDuoWasOn = NO;

static void DuoSyncTick(void) {
    if (!DuoShouldShow()) {
        // 设置被关掉或变窄屏：恢复原底栏并收起侧栏
        if (gDuoWasOn) {
            gDuoWasOn = NO;
            UIView *tabBar = DuoFindTabBar();
            if (tabBar) {
                tabBar.alpha = 1;
                tabBar.userInteractionEnabled = YES;
            }
            gSideBar.hidden = YES;
            [gSyncTimer invalidate];
            gSyncTimer = nil;
        }
        return;
    }
    gDuoWasOn = YES;
    UIWindow *window = DuoKeyWindow();
    UIView *tabBar = DuoFindTabBar();
    if (!window || !tabBar) {
        gSideBar.hidden = YES;
        return;
    }
    // 抖音自己把底栏藏了（比如进了二级页面），侧栏也跟着藏
    if (tabBar.hidden) {
        gSideBar.hidden = YES;
        return;
    }
    // 藏住原底栏（只改透明度与触摸，hidden 留给抖音自己控制）
    tabBar.alpha = 0;
    tabBar.userInteractionEnabled = NO;

    NSArray<UIButton *> *src = DuoSortedSourceButtons(tabBar);
    if (src.count == 0) {
        gSideBar.hidden = YES;
        return;
    }
    if (!gSideBar) {
        gSideBar = [[DYYYDuoSideBarView alloc] initWithFrame:CGRectZero];
        gSideBar.hidden = YES;
    }
    if (!gSideBar.superview) {
        [window addSubview:gSideBar];
    }
    // 侧栏要盖在最上面
    [window bringSubviewToFront:gSideBar];
    [gSideBar syncWithSourceButtons:src tabBar:tabBar];
    [gSideBar layoutInWindow:window];
    gSideBar.hidden = NO;
}

static void DuoEnsureTimer(void) {
    if (!gSyncTimer) {
        gSyncTimer = [NSTimer scheduledTimerWithTimeInterval:0.4
                                                      target:[DYYYDuoSideBarView class]
                                                    selector:@selector(duoTimerFired)
                                                    userInfo:nil
                                                     repeats:YES];
    }
}

@implementation DYYYDuoSideBarView (Timer)
+ (void)duoTimerFired {
    DuoSyncTick();
}
@end

#pragma mark - Hooks

%hook AWENormalModeTabBar

- (void)layoutSubviews {
    %orig;
    if (DuoShouldShow()) {
        self.alpha = 0;
        self.userInteractionEnabled = NO;
        DuoEnsureTimer();
        DuoSyncTick();
    } else if (gDuoWasOn) {
        // 从宽屏切回窄屏或开关被关：恢复原底栏
        self.alpha = 1;
        self.userInteractionEnabled = YES;
        gDuoWasOn = NO;
        gSideBar.hidden = YES;
        [gSyncTimer invalidate];
        gSyncTimer = nil;
    }
}

%end
