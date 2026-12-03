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

/// De dónde sale la voz de las preguntas.
typedef NS_ENUM(NSInteger, ClaudeMicSource) {
    /// Micrófono de los lentes como micrófono Bluetooth (los lentes pasan a modo llamada).
    ClaudeMicSourceGlassesCall = 0,
    /// Micrófono del iPhone.
    ClaudeMicSourcePhone = 1,
    /// La voz de los lentes llega como datos por Bluetooth LE (sin el micrófono de iOS):
    /// funciona con la app cerrada y sin modo llamada. Si falla, usa el micrófono de siempre.
    ClaudeMicSourceGlassesData = 2,
};

/// Reconocimiento de voz nuevo de Apple (iOS 26). Lo implementa Swift (ModernSpeech) y se lo
/// entrega a ClaudeBridge al abrir la app. Los avisos llegan en el hilo principal.
@protocol LentesSpeechEngine <NSObject>
/// NO si la app se compiló sin el SDK de iOS 26 o el iPhone tiene una versión anterior.
@property (nonatomic, readonly) BOOL engineAvailable;
- (void)startWithWords:(NSArray<NSString *> *)words
                onText:(void (^)(NSString *text))onText
               onError:(void (^)(NSString *reason))onError NS_SWIFT_NAME(start(words:onText:onError:));
/// Se puede llamar desde cualquier hilo (hilo de audio).
- (void)appendBuffer:(AVAudioPCMBuffer *)buffer NS_SWIFT_NAME(append(_:));
- (void)stop;
/// Descarga el idioma si falta. El texto es para mostrar en Ajustes.
- (void)prepareWithCompletion:(void (^)(NSString *message))completion NS_SWIFT_NAME(prepare(completion:));
@end

@interface ClaudeBridge : NSObject

/// Motor de voz nuevo (lo pone Swift al abrir la app).
@property (nonatomic, strong, nullable) id<LentesSpeechEngine> modernSpeech;
/// Usar el motor de voz nuevo de Apple (iOS 26) en vez del reconocimiento de siempre. Por defecto NO.
+ (BOOL)modernRecognition;
+ (void)setModernRecognition:(BOOL)on;

+ (instancetype)shared;

/// Dice un aviso corto por los lentes (p. ej. un recordatorio) si el asistente está libre.
/// Devuelve NO si está ocupado (escuchando, pensando o hablando). Hilo principal.
- (BOOL)announce:(NSString *)text;

/// Compatibilidad con la pantalla de herramientas: se llama en el hilo principal.
@property (nonatomic, copy, nullable) void (^statusHandler)(NSString *status);

@property (nonatomic, readonly) BOOL busy;
/// Mientras está en YES (por ejemplo, durante la traducción en vivo) se ignoran los botones de los lentes.
@property (nonatomic, assign) BOOL suspended;
@property (nonatomic, readonly, copy) NSString *lastStatus;

/// Historial: diccionarios con fecha (NSDate), pregunta, respuesta, acciones y, si hay, imagen (nombre de archivo).
@property (nonatomic, readonly) NSArray<NSDictionary *> *entries;
- (nullable UIImage *)imageForEntry:(NSDictionary *)entry;
- (void)clearEntries;
/// Cambia el texto de la pregunta de una entrada del historial (corrección de lo que se entendió).
/// La entrada se busca por su fecha. Devuelve NO si no la encontró.
- (BOOL)updateQuestion:(NSString *)question forEntryDated:(NSDate *)date NS_SWIFT_NAME(updateQuestion(_:forEntryDated:));

/// Llamar cuando llega una foto de IA desde los lentes.
- (void)handleGlassesImage:(NSData *)imageData;
/// Los lentes avisaron que hay una foto en camino: empieza a escuchar sin esperarla.
- (void)photoIncoming;
/// Pregunta escrita (o con foto HD). Si speak es NO, la respuesta solo aparece en el chat.
- (void)askText:(NSString *)text image:(nullable NSData *)image speak:(BOOL)speak NS_SWIFT_NAME(ask(text:image:speak:));
/// Botón de voz de los lentes (o "Hey Cyan"): si el asistente está activo termina la
/// conversación; si está libre, empieza una nueva.
- (void)askWithoutImage;
/// Botón "Preguntar" de la app: corta lo que esté haciendo y empieza a escuchar.
- (void)askByVoice;
/// Pregunta por voz sobre una foto que ya está en el iPhone (por ejemplo, la Foto HD).
- (void)askByVoiceWithImage:(NSData *)image NS_SWIFT_NAME(askByVoice(image:));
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
/// Voz que se usa para hablar.
+ (AVSpeechSynthesisVoice *)selectedVoice;
/// Nombre legible de la voz que se está usando.
+ (NSString *)currentVoiceName;
/// Dice una frase de prueba con la voz actual.
- (void)previewVoice;
+ (void)setContinueListening:(BOOL)on;
/// Avisar con un bip corto (en vez de decir "Te escucho") que ya puede hablar. Por defecto sí.
+ (BOOL)beepCue;
+ (void)setBeepCue:(BOOL)on;
/// Empezar a hablar apenas Claude escribe la primera frase (streaming). Por defecto sí.
/// Si el streaming falla, la app vuelve sola al modo normal hasta que se reinicie.
/// Reconocimiento de voz en línea (servidor de Apple): entiende mejor que el del iPhone. Por
/// defecto sí; si falla, usa el del iPhone por 5 minutos.
+ (BOOL)serverRecognition;
+ (void)setServerRecognition:(BOOL)on;
/// Cuánto esperar en silencio para dar por terminada la pregunta: 0 = corta, 1 = normal (por
/// defecto), 2 = larga.
+ (NSInteger)pauseLevel;
+ (void)setPauseLevel:(NSInteger)level;
+ (BOOL)streamingEnabled;
+ (void)setStreamingEnabled:(BOOL)on;
/// Escuchar con el micrófono del iPhone: el audio de los lentes queda siempre en alta calidad
/// (sin pasar al perfil de llamada) y responde más rápido. Por defecto NO (micrófono de los lentes).
+ (BOOL)useiPhoneMic;
+ (void)setUseiPhoneMic:(BOOL)on;
+ (ClaudeMicSource)micSource;
+ (void)setMicSource:(ClaudeMicSource)source;
/// Nombre legible de la fuente de voz actual (para el registro).
+ (NSString *)micSourceName;

@end

NS_ASSUME_NONNULL_END
