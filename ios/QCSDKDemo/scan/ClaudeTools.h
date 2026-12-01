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

/// Recordatorios con hora avisados por la app como "urgentes" (traspasan No molestar y los modos
/// de concentración). Solo funciona en la versión de TestFlight (cuenta pagada); con la gratuita
/// el aviso llega igual, pero como uno normal. Por defecto sí.
@property (class, nonatomic) BOOL urgentReminders;

/// Búsqueda en las grabaciones de audio (la pone RecordingStore, en Swift, al abrir la app).
@property (nonatomic, copy, nullable) NSString *(^recordingSearch)(NSString *query);
/// Foto HD por Wi-Fi para la IA (la pone Swift, HDPhotoTool). completion(jpeg o nil, mensaje).
@property (nonatomic, copy, nullable) void (^hdPhotoCapture)(void (^completion)(NSData * _Nullable jpeg, NSString *message));
/// Foto que dejó la herramienta foto_hd: ClaudeBridge la manda a la IA junto con el resultado.
@property (nonatomic, strong, nullable) NSData *pendingToolImage;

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
