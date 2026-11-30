//
//  GlassesLocator.h
//  "¿Dónde dejé mis lentes?": cuando los lentes se desconectan, guarda la ubicación del iPhone
//  y la hora. Como los lentes se desconectan al alejarse unos metros, ese punto es donde quedaron.
//  Con permiso de ubicación "Al usar la app", iOS puede no entregar la ubicación con la app
//  cerrada: entonces se usa la última conocida (si es reciente) y se anota en el registro.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Se publica cuando cambia el último lugar guardado.
extern NSString * const GlassesLocatorChangedNotification;

@interface GlassesLocator : NSObject

+ (instancetype)shared;

/// Último lugar donde se desconectaron, o nil. Claves: lat, lon (NSNumber), precision (metros),
/// fecha (NSDate, cuándo se desconectaron), edad (segundos que tenía la ubicación al guardarla),
/// direccion (NSString, puede faltar).
@property (nonatomic, readonly, nullable) NSDictionary *lastSeen;

/// Lo llama GlassesHub cuando los lentes pasan de conectados a desconectados.
- (void)glassesDisconnected;

/// Texto para Claude (herramienta ubicacion_lentes).
- (NSString *)describeForAssistant:(BOOL)connectedNow;

/// "hace 25 min" / "hoy a las 14:32" / "ayer a las 20:10".
- (NSString *)whenText:(NSDate *)date;

/// Si la app tiene permiso de ubicación "Siempre" (funciona mejor con la app cerrada).
@property (nonatomic, readonly) BOOL hasAlwaysPermission;

@end

NS_ASSUME_NONNULL_END
