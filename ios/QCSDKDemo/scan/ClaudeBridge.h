//
//  ClaudeBridge.h
//  QCSDKDemo
//
//  Puente lentes -> Claude: recibe la foto de los lentes, escucha la pregunta
//  por el micrófono Bluetooth, la envía a la API de Claude y lee la respuesta
//  en voz alta por los parlantes de los lentes.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ClaudeBridge : NSObject

+ (instancetype)shared;

/// Se llama en el hilo principal cada vez que cambia el estado
/// ("Escuchando…", "Pensando…", "Hablando…", "" cuando termina).
@property (nonatomic, copy, nullable) void (^statusHandler)(NSString *status);

/// YES mientras hay una pregunta en curso.
@property (nonatomic, readonly) BOOL busy;

/// Llamar cuando llega una foto de IA desde los lentes (botón de los lentes).
- (void)handleGlassesImage:(NSData *)imageData;

/// Pregunta solo por voz, sin foto (botón en la app).
- (void)askWithoutImage;

/// Borra el historial de la conversación.
- (void)resetConversation;

/// Clave de la API de Anthropic (se guarda en el llavero del iPhone).
+ (nullable NSString *)apiKey;
+ (void)setApiKey:(nullable NSString *)key;

/// Modelo de Claude a usar (por defecto claude-sonnet-5-5).
+ (NSString *)model;
+ (void)setModel:(NSString *)model;

@end

NS_ASSUME_NONNULL_END
