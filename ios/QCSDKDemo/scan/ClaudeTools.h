//
//  ClaudeTools.h
//  Herramientas que Claude puede usar desde el iPhone:
//  recordatorios, calendario, lugares cercanos y rutas en Mapas.
//

#import <Foundation/Foundation.h>
#import <UserNotifications/UserNotifications.h>

NS_ASSUME_NONNULL_BEGIN

/// También es el delegado de las notificaciones: al tocar "abrir la ruta" se abre Mapas.
@interface ClaudeTools : NSObject <UNUserNotificationCenterDelegate>

+ (instancetype)shared;

/// Llamar al abrir la app: toma las notificaciones y guarda lo que quedó pendiente.
- (void)setUp;

/// Definiciones de herramientas para la API de Claude.
- (NSArray<NSDictionary *> *)toolDefinitions;

/// Texto corto para mostrar mientras se ejecuta la herramienta.
- (NSString *)statusForTool:(NSString *)name;

/// Ejecuta una herramienta. El resultado (texto) se entrega en el hilo principal.
- (void)runTool:(NSString *)name
          input:(NSDictionary *)input
     completion:(void (^)(NSString *result, BOOL isError))completion;

@end

NS_ASSUME_NONNULL_END
