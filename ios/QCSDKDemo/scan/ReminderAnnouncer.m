//
//  ReminderAnnouncer.m
//  Dice por los lentes, a su hora, los avisos de la memoria ("recuérdame a las 9…").
//
//  iOS no despierta a la app cuando llega la hora de un recordatorio. Con la app abierta basta un
//  temporizador. En segundo plano la app se despierta cada vez que los lentes mandan algo por
//  Bluetooth; mientras haya un recordatorio en las próximas horas, la app le pide la batería a los
//  lentes cada ~18 s (una consulta mínima) y su respuesta la vuelve a despertar: así alcanza a
//  avisar a la hora aunque la app esté cerrada. Si los lentes no están conectados no se dice
//  (avisa la notificación del iPhone, como siempre).
//

#import "ReminderAnnouncer.h"
#import <UIKit/UIKit.h>
#import "ClaudeMemory.h"
#import "GlassesHub.h"
#import "ClaudeBridge.h"

static NSString * const kEnabledKey = @"LentesDecirRecordatorios";
static NSString * const kListKey    = @"LentesRecordatoriosPorDecir";
static const NSTimeInterval kLateLimit   = 15 * 60;   // si pasó más que esto, ya no se dice
static const NSTimeInterval kAwakeWindow = 12 * 3600; // mantener despierta si falta menos que esto
static const NSTimeInterval kPingEvery   = 18;        // cada cuánto se consulta a los lentes en segundo plano

@interface ReminderAnnouncer ()
@property (nonatomic, strong) NSTimer *dueTimer;
@property (nonatomic, assign) UIBackgroundTaskIdentifier bgTask;
@property (nonatomic, assign) BOOL pingPending;
@property (nonatomic, assign) BOOL retryPending;
@property (nonatomic, strong) NSDate *lastCheck;
@property (nonatomic, assign) BOOL keepingAwake;
@end

@implementation ReminderAnnouncer

+ (instancetype)shared {
    static ReminderAnnouncer *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[ReminderAnnouncer alloc] init]; });
    return s;
}

+ (BOOL)enabled {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kEnabledKey];
    return v ? [v boolValue] : YES;
}

+ (void)setEnabled:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:kEnabledKey];
    dispatch_async(dispatch_get_main_queue(), ^{ [[ReminderAnnouncer shared] check]; });
}

- (instancetype)init {
    if ((self = [super init])) {
        _bgTask = UIBackgroundTaskInvalid;
    }
    return self;
}

- (void)start {
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    // Cualquier cosa que llegue de los lentes (batería, botones, reportes) despierta a la app.
    [nc addObserver:self selector:@selector(somethingHappened) name:GlassesHubDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(somethingHappened) name:UIApplicationDidBecomeActiveNotification object:nil];
    [nc addObserver:self selector:@selector(somethingHappened) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [nc addObserver:self selector:@selector(somethingHappened) name:UIApplicationProtectedDataDidBecomeAvailable object:nil];
    dispatch_async(dispatch_get_main_queue(), ^{ [self check]; });
}

- (void)log:(NSString *)line {
    [[GlassesHub shared] logEvent:[@"Recordatorios en voz: " stringByAppendingString:line]];
}

#pragma mark - Lista

- (NSMutableArray<NSMutableDictionary *> *)loadList {
    NSArray *saved = [[NSUserDefaults standardUserDefaults] arrayForKey:kListKey];
    NSMutableArray *list = [NSMutableArray array];
    for (NSDictionary *d in saved) if ([d isKindOfClass:[NSDictionary class]]) [list addObject:[d mutableCopy]];
    return list;
}

- (void)saveList:(NSArray *)list {
    [[NSUserDefaults standardUserDefaults] setObject:list forKey:kListKey];
}

/// Agrega o actualiza (por id). No vuelve a decir uno ya dicho salvo que cambie la hora.
- (BOOL)upsertIdentifier:(NSString *)identifier title:(NSString *)title notes:(NSString *)notes date:(NSDate *)date
                    into:(NSMutableArray<NSMutableDictionary *> *)list {
    NSTimeInterval t = date.timeIntervalSince1970;
    for (NSMutableDictionary *d in list) {
        if (![d[@"id"] isEqual:identifier]) continue;
        BOOL changed = fabs([d[@"fecha"] doubleValue] - t) > 1 || ![d[@"titulo"] isEqual:title];
        if (!changed) return NO;
        d[@"titulo"] = title;
        d[@"notas"] = notes ?: @"";
        d[@"fecha"] = @(t);
        d[@"dicho"] = @NO;
        return YES;
    }
    [list addObject:[@{ @"id": identifier, @"titulo": title, @"notas": notes ?: @"", @"fecha": @(t), @"dicho": @NO } mutableCopy]];
    return YES;
}

- (void)addReminderWithIdentifier:(NSString *)identifier title:(NSString *)title notes:(NSString *)notes date:(NSDate *)date {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray *list = [self loadList];
        if ([self upsertIdentifier:identifier title:title notes:notes date:date into:list]) [self saveList:list];
        [self check];
    });
}

- (void)removeIdentifier:(NSString *)identifier {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray *list = [self loadList];
        NSIndexSet *gone = [list indexesOfObjectsPassingTest:^BOOL(NSMutableDictionary *d, NSUInteger i, BOOL *stop) {
            return [d[@"id"] isEqual:identifier];
        }];
        if (gone.count == 0) return;
        [list removeObjectsAtIndexes:gone];
        [self saveList:list];
        [self check];
    });
}

#pragma mark - Revisar

- (void)somethingHappened {
    // Muchos avisos de los lentes llegan seguidos: basta revisar una vez por segundo.
    if (self.lastCheck && [[NSDate date] timeIntervalSinceDate:self.lastCheck] < 1) return;
    [self check];
}

- (void)check {
    if (![NSThread isMainThread]) { dispatch_async(dispatch_get_main_queue(), ^{ [self check]; }); return; }
    self.lastCheck = [NSDate date];

    NSMutableArray<NSMutableDictionary *> *list = [self loadList];
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    NSMutableArray<NSMutableDictionary *> *due = [NSMutableArray array];
    NSMutableArray *keep = [NSMutableArray array];
    BOOL dirty = NO;
    double next = 0;
    for (NSMutableDictionary *d in list) {
        double t = [d[@"fecha"] doubleValue];
        if (now - t > 24 * 3600) continue;  // limpiar los viejos
        [keep addObject:d];
        if ([d[@"dicho"] boolValue]) continue;
        // Si borraste el recuerdo (en Ajustes → Memoria), su aviso ya no se dice.
        NSString *ident = d[@"id"];
        if ([ident hasPrefix:@"aviso-"] && ![self memoryHas:[ident substringFromIndex:6]]) { d[@"dicho"] = @YES; dirty = YES; continue; }
        if (t <= now + 1 && now - t <= kLateLimit) [due addObject:d];
        else if (t > now && (next == 0 || t < next)) next = t;
    }
    if (dirty || keep.count != list.count) [self saveList:keep];

    BOOL on = ReminderAnnouncer.enabled;
    BOOL connected = [GlassesHub shared].state == QCStateConnected;
    if (on && due.count && connected) [self announce:due list:keep];

    // Con la app abierta (o despierta) un temporizador justo a la hora del próximo.
    [self.dueTimer invalidate]; self.dueTimer = nil;
    if (on && next > 0) {
        NSTimeInterval wait = MAX(0.5, next - now);
        __weak typeof(self) weakSelf = self;
        self.dueTimer = [NSTimer scheduledTimerWithTimeInterval:wait repeats:NO block:^(NSTimer *timer) { [weakSelf check]; }];
    }
    [self keepAwakeUntil:(on && connected) ? next : 0];
}

- (BOOL)memoryHas:(NSString *)identifier {
    for (NSDictionary *item in [ClaudeMemory shared].items) if ([item[@"id"] isEqual:identifier]) return YES;
    return NO;
}

- (void)announce:(NSArray<NSMutableDictionary *> *)due list:(NSArray *)list {
    ClaudeBridge *bridge = [ClaudeBridge shared];
    if (bridge.busy || bridge.suspended) {
        // Está conversando (o traduciendo en vivo): se dice apenas termine.
        if (!self.retryPending) {
            self.retryPending = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                self.retryPending = NO;
                [self check];
            });
        }
        return;
    }
    NSMutableArray *parts = [NSMutableArray array];
    for (NSDictionary *d in due) {
        NSString *notes = [d[@"notas"] isKindOfClass:[NSString class]] ? d[@"notas"] : @"";
        NSString *one = [d[@"titulo"] description];
        if (notes.length && notes.length < 160) one = [NSString stringWithFormat:@"%@. %@", one, notes];
        [parts addObject:one];
    }
    NSString *text = parts.count == 1
        ? [NSString stringWithFormat:@"Recordatorio: %@", parts.firstObject]
        : [NSString stringWithFormat:@"Tienes %lu recordatorios: %@", (unsigned long)parts.count, [parts componentsJoinedByString:@". "]];
    if (![bridge announce:text]) return;
    for (NSMutableDictionary *d in due) d[@"dicho"] = @YES;
    [self saveList:list];
    NSTimeInterval late = [[NSDate date] timeIntervalSince1970] - [due.firstObject[@"fecha"] doubleValue];
    [self log:[NSString stringWithFormat:@"dicho \"%@\" (%.0f s después de la hora; app %@)", parts.firstObject, MAX(0, late),
               [UIApplication sharedApplication].applicationState == UIApplicationStateActive ? @"abierta" : @"en segundo plano"]];
}

#pragma mark - Mantener despierta en segundo plano

/// En segundo plano iOS congela la app. Si falta poco para un recordatorio y los lentes están
/// conectados, se pide la batería a los lentes un poco antes de que se acabe el tiempo: la
/// respuesta por Bluetooth despierta a la app de nuevo y se repite hasta la hora.
- (void)keepAwakeUntil:(double)next {
    BOOL background = [UIApplication sharedApplication].applicationState != UIApplicationStateActive;
    double now = [[NSDate date] timeIntervalSince1970];
    BOOL needed = background && next > 0 && next - now < kAwakeWindow;
    if (needed != self.keepingAwake) {
        self.keepingAwake = needed;
        if (needed) [self log:[NSString stringWithFormat:@"la app queda atenta en segundo plano (próximo en %.0f min)", (next - now) / 60]];
    }
    if (!needed) { [self endBackgroundTask]; return; }
    if (self.pingPending) return;
    if (self.bgTask == UIBackgroundTaskInvalid) {
        __weak typeof(self) weakSelf = self;
        self.bgTask = [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"recordatorio" expirationHandler:^{
            [weakSelf endBackgroundTask];
        }];
    }
    self.pingPending = YES;
    NSTimeInterval wait = MIN(kPingEvery, MAX(0.5, next - now));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.pingPending = NO;
        [self check];
        if (self.keepingAwake) [[GlassesHub shared] refreshBattery];  // la respuesta vuelve a despertar a la app
        // Dejar un momento para que salga la consulta antes de soltar el tiempo extra.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!self.pingPending) [self endBackgroundTask];
        });
    });
}

- (void)endBackgroundTask {
    if (self.bgTask == UIBackgroundTaskInvalid) return;
    UIBackgroundTaskIdentifier t = self.bgTask;
    self.bgTask = UIBackgroundTaskInvalid;
    [[UIApplication sharedApplication] endBackgroundTask:t];
}

@end
