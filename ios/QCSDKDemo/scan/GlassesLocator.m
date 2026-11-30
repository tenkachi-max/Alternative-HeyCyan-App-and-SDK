//
//  GlassesLocator.m
//

#import "GlassesLocator.h"
#import "GlassesHub.h"
#import <CoreLocation/CoreLocation.h>
#import <UIKit/UIKit.h>

NSString * const GlassesLocatorChangedNotification = @"GlassesLocatorChangedNotification";

static NSString * const kLastSeenKey = @"GlassesLastSeen";
static const NSTimeInterval kLocationTimeout = 15.0;   // esperar la ubicación nueva
static const NSTimeInterval kMaxCachedAge    = 3600;   // última conocida: sirve si tiene menos de 1 h

@interface GlassesLocator () <CLLocationManagerDelegate>
@property (nonatomic, strong) CLLocationManager *manager;
@property (nonatomic, strong, nullable) NSDate *disconnectedAt;
@property (nonatomic, assign) BOOL waiting;
@property (nonatomic, assign) UIBackgroundTaskIdentifier bgTask;
@property (nonatomic, assign) NSUInteger token;
@end

@implementation GlassesLocator

+ (instancetype)shared {
    static GlassesLocator *locator;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ locator = [[GlassesLocator alloc] init]; });
    return locator;
}

- (instancetype)init {
    if ((self = [super init])) {
        _bgTask = UIBackgroundTaskInvalid;
    }
    return self;
}

- (void)log:(NSString *)line {
    [[GlassesHub shared] logEvent:[@"Dónde dejé los lentes: " stringByAppendingString:line]];
}

- (CLLocationManager *)locationManager {
    if (!self.manager) {
        self.manager = [[CLLocationManager alloc] init];
        self.manager.delegate = self;
        self.manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters;
    }
    return self.manager;
}

- (BOOL)hasAlwaysPermission {
    return [self locationManager].authorizationStatus == kCLAuthorizationStatusAuthorizedAlways;
}

#pragma mark - Guardado

- (NSDictionary *)lastSeen {
    NSDictionary *d = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kLastSeenKey];
    if (![d[@"lat"] isKindOfClass:[NSNumber class]] || ![d[@"lon"] isKindOfClass:[NSNumber class]]) return nil;
    NSMutableDictionary *out = [d mutableCopy];
    out[@"fecha"] = [NSDate dateWithTimeIntervalSince1970:[d[@"fecha"] doubleValue]];
    return out;
}

- (void)saveLocation:(CLLocation *)location at:(NSDate *)when {
    NSTimeInterval age = MAX(0, [when timeIntervalSinceDate:location.timestamp]);
    NSDictionary *d = @{ @"lat": @(location.coordinate.latitude),
                         @"lon": @(location.coordinate.longitude),
                         @"precision": @(location.horizontalAccuracy),
                         @"fecha": @([when timeIntervalSince1970]),
                         @"edad": @(age) };
    [[NSUserDefaults standardUserDefaults] setObject:d forKey:kLastSeenKey];
    [self log:[NSString stringWithFormat:@"ubicación guardada (±%.0f m%@)", location.horizontalAccuracy,
               age > 60 ? [NSString stringWithFormat:@", de hace %.0f min", age / 60] : @""]];
    [self notifyChanged];

    // Dirección (si hay internet): sirve para decirla en voz alta.
    [[[CLGeocoder alloc] init] reverseGeocodeLocation:location completionHandler:^(NSArray<CLPlacemark *> *placemarks, NSError *error) {
        CLPlacemark *p = placemarks.firstObject;
        if (!p) return;
        NSMutableArray *parts = [NSMutableArray array];
        NSString *street = p.thoroughfare.length ? [NSString stringWithFormat:@"%@%@", p.thoroughfare,
                            p.subThoroughfare.length ? [@" " stringByAppendingString:p.subThoroughfare] : @""] : nil;
        if (p.name.length && ![p.name isEqualToString:street]) [parts addObject:p.name];
        if (street) [parts addObject:street];
        if (p.locality.length) [parts addObject:p.locality];
        if (parts.count == 0) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSMutableDictionary *stored = [[[NSUserDefaults standardUserDefaults] dictionaryForKey:kLastSeenKey] mutableCopy];
            if (!stored || [stored[@"fecha"] doubleValue] != [when timeIntervalSince1970]) return;  // ya hay uno más nuevo
            stored[@"direccion"] = [parts componentsJoinedByString:@", "];
            [[NSUserDefaults standardUserDefaults] setObject:stored forKey:kLastSeenKey];
            [self notifyChanged];
        });
    }];
}

- (void)notifyChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:GlassesLocatorChangedNotification object:self];
    });
}

#pragma mark - Desconexión

- (void)glassesDisconnected {
    dispatch_async(dispatch_get_main_queue(), ^{
        CLLocationManager *m = [self locationManager];
        CLAuthorizationStatus status = m.authorizationStatus;
        if (status != kCLAuthorizationStatusAuthorizedAlways && status != kCLAuthorizationStatusAuthorizedWhenInUse) {
            [self log:@"sin permiso de ubicación: no se guardó dónde quedaron"];
            return;
        }
        self.disconnectedAt = [NSDate date];
        self.waiting = YES;
        NSUInteger t = ++self.token;
        // Mantener la app despierta unos segundos para recibir la ubicación.
        if (self.bgTask == UIBackgroundTaskInvalid) {
            __weak typeof(self) weakSelf = self;
            self.bgTask = [[UIApplication sharedApplication] beginBackgroundTaskWithName:@"GlassesLocator" expirationHandler:^{
                [weakSelf finishWithLocation:nil token:t];
            }];
        }
        [m requestLocation];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLocationTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self finishWithLocation:nil token:t];
        });
    });
}

/// location nil = no llegó una nueva: se usa la última conocida si es reciente.
- (void)finishWithLocation:(CLLocation *)location token:(NSUInteger)t {
    if (!self.waiting || t != self.token) return;
    self.waiting = NO;
    CLLocation *chosen = location;
    if (!chosen) {
        CLLocation *cached = self.manager.location;
        if (cached && [[NSDate date] timeIntervalSinceDate:cached.timestamp] < kMaxCachedAge) {
            chosen = cached;
            BOOL background = [UIApplication sharedApplication].applicationState != UIApplicationStateActive;
            [self log:[NSString stringWithFormat:@"no llegó la ubicación nueva%@: se usa la última conocida",
                       background && !self.hasAlwaysPermission ? @" (app cerrada y permiso \"Al usar la app\")" : @""]];
        }
    }
    if (chosen) [self saveLocation:chosen at:self.disconnectedAt ?: [NSDate date]];
    else [self log:@"no se pudo obtener la ubicación (con la app cerrada iOS necesita el permiso \"Siempre\")"];
    if (self.bgTask != UIBackgroundTaskInvalid) {
        [[UIApplication sharedApplication] endBackgroundTask:self.bgTask];
        self.bgTask = UIBackgroundTaskInvalid;
    }
}

- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
    if (self.waiting) [self finishWithLocation:locations.lastObject token:self.token];
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    if (self.waiting) [self finishWithLocation:nil token:self.token];
}

#pragma mark - Textos

- (NSString *)whenText:(NSDate *)date {
    NSTimeInterval ago = -[date timeIntervalSinceNow];
    if (ago < 60) return @"recién";
    if (ago < 3600) return [NSString stringWithFormat:@"hace %.0f min", ago / 60];
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"es_CL"];
    NSCalendar *cal = [NSCalendar currentCalendar];
    if ([cal isDateInToday:date]) { f.dateFormat = @"'hoy a las' HH:mm"; }
    else if ([cal isDateInYesterday:date]) { f.dateFormat = @"'ayer a las' HH:mm"; }
    else { f.dateFormat = @"EEEE d 'de' MMMM 'a las' HH:mm"; }
    return [f stringFromDate:date];
}

- (NSString *)describeForAssistant:(BOOL)connectedNow {
    NSDictionary *seen = self.lastSeen;
    if (!seen) {
        return connectedNow
            ? @"Los lentes están conectados ahora mismo (la persona los tiene cerca o puestos). No hay registro de una desconexión anterior."
            : @"No hay registro de dónde se desconectaron los lentes (puede faltar el permiso de ubicación).";
    }
    NSMutableString *s = [NSMutableString string];
    if (connectedNow) [s appendString:@"Los lentes están conectados ahora mismo (los tiene cerca o puestos). "];
    [s appendFormat:@"La última vez que se desconectaron fue %@", [self whenText:seen[@"fecha"]]];
    if ([seen[@"direccion"] isKindOfClass:[NSString class]]) [s appendFormat:@", cerca de %@", seen[@"direccion"]];
    [s appendFormat:@" (precisión de unos %.0f metros", [seen[@"precision"] doubleValue]];
    if ([seen[@"edad"] doubleValue] > 120) [s appendFormat:@"; la ubicación era de %.0f minutos antes", [seen[@"edad"] doubleValue] / 60];
    [s appendFormat:@"). Coordenadas para abrir_ruta: %.6f,%.6f.", [seen[@"lat"] doubleValue], [seen[@"lon"] doubleValue]];
    return s;
}

@end
