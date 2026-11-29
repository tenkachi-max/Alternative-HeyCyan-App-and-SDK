//
//  ClaudeBridge.h
//  QCSDKDemo
//
//  Puente lentes -> Claude: recibe la foto de los lentes, escucha la pregunta
//  por el micrófono Bluetooth, la envía a la API de Claude (con búsqueda web y
//  herramientas del iPhone) y lee la respuesta en voz alta por los lentes.
//

#import <UIKit/UIKit.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Se publica cuando cambia el estado (userInfo[@"status"]).
extern NSString * const ClaudeBridgeStatusNotification;
/// Se publica cuando cambia el historial de conversaciones.
extern NSString * const ClaudeBridgeEntriesNotification;

@interface ClaudeBridge : NSObject

+ (instancetype)shared;

/// Compatibilidad con la pantalla de herramientas: se llama en el hilo principal.
@property (nonatomic, copy, nullable) void (^statusHandler)(NSString *status);

@property (nonatomic, readonly) BOOL busy;
@property (nonatomic, readonly, copy) NSString *lastStatus;

/// Historial: diccionarios con fecha (NSDate), pregunta, respuesta, acciones y, si hay, imagen (nombre de archivo).
@property (nonatomic, readonly) NSArray<NSDictionary *> *entries;
- (nullable UIImage *)imageForEntry:(NSDictionary *)entry;
- (void)clearEntries;

/// Llamar cuando llega una foto de IA desde los lentes.
- (void)handleGlassesImage:(NSData *)imageData;
/// Los lentes avisaron que hay una foto en camino: empieza a escuchar sin esperarla.
- (void)photoIncoming;
/// Pregunta solo por voz, sin foto.
- (void)askWithoutImage;
/// Borra el contexto de la conversación (no el historial guardado).
- (void)resetConversation;
/// Detiene lo que esté haciendo (escuchar o hablar).
- (void)stop;

+ (nullable NSString *)apiKey;
+ (void)setApiKey:(nullable NSString *)key;
+ (NSString *)model;
+ (void)setModel:(NSString *)model;
/// Seguir escuchando unos segundos después de responder (por defecto sí).
+ (BOOL)continueListening;

/// Voces en español instaladas, primero las femeninas de mejor calidad.
+ (NSArray<AVSpeechSynthesisVoice *> *)spanishVoices;
/// Voz elegida (nil = automática: la mejor voz femenina instalada).
+ (nullable NSString *)voiceIdentifier;
+ (void)setVoiceIdentifier:(nullable NSString *)identifier;
/// Nombre legible de la voz que se está usando.
+ (NSString *)currentVoiceName;
/// Dice una frase de prueba con la voz actual.
- (void)previewVoice;
+ (void)setContinueListening:(BOOL)on;

@end

NS_ASSUME_NONNULL_END
