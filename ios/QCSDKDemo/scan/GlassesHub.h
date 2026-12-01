//
//  GlassesHub.h
//  Punto central de conexión con los lentes: estado, batería y fotos de IA.
//

#import <Foundation/Foundation.h>
#import "QCCentralManager.h"

NS_ASSUME_NONNULL_BEGIN

/// Se publica cada vez que cambia el estado, la batería o llega una foto.
extern NSString * const GlassesHubDidChangeNotification;
/// Los lentes avisan que hay una grabación de audio nueva (subió el contador de audios).
extern NSString * const GlassesHubNewRecordingNotification;

@interface GlassesHub : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) QCState state;
@property (nonatomic, readonly) NSInteger battery;      // -1 si no se sabe
@property (nonatomic, readonly) BOOL charging;
@property (nonatomic, readonly, nullable) NSString *deviceName;

/// Contadores de archivos guardados en los lentes (se actualizan con sus reportes).
@property (nonatomic, readonly) NSInteger photoCount;
@property (nonatomic, readonly) NSInteger videoCount;
@property (nonatomic, readonly) NSInteger audioCount;
@property (nonatomic, readonly) BOOL recordingVideo;

/// Captura desde la app.
- (void)takePhoto;
/// Saca una foto normal (para la Foto HD). completion(NO, modo) si los lentes estaban ocupados.
- (void)takePhotoWithCompletion:(void (^)(BOOL ok, NSInteger mode))completion NS_SWIFT_NAME(takePhoto(completion:));
/// Hay una foto de IA en camino por Bluetooth (avisada y todavía no recibida).
@property (nonatomic, readonly) BOOL photoInTransit;
- (void)startVideo;
- (void)stopVideo;

/// Transferencia por Wi-Fi: los lentes encienden su red y entregan nombre y clave.
- (void)openWiFiTransfer:(void (^)(NSString * _Nullable ssid, NSString * _Nullable password, NSString * _Nullable error))completion NS_SWIFT_NAME(openWiFiTransfer(completion:));
/// IP de los lentes en su red Wi-Fi (nil si no se sabe).
- (void)fetchGlassesIP:(void (^)(NSString * _Nullable ip))completion NS_SWIFT_NAME(fetchGlassesIP(completion:));
/// Apaga la red Wi-Fi de los lentes al terminar.
- (void)stopWiFiTransfer;

/// Registro de señales recibidas de los lentes (diagnóstico), más reciente primero.
@property (nonatomic, readonly) NSArray<NSString *> *eventLog;
- (void)clearEventLog;
/// Agrega una línea al registro (lo usan también el asistente y el audio).
- (void)logEvent:(NSString *)line NS_SWIFT_NAME(logEvent(_:));

/// Vuelve a tomar los delegados del SDK (llamar en viewWillAppear de cada pantalla).
- (void)claimDelegates;
- (void)refreshBattery;
/// Pide a los lentes una foto de IA (igual que el gesto de los lentes).
- (void)takeAIPhoto;
/// Trozos que han llegado de la foto en curso (0 si todavía ninguno).
@property (nonatomic, readonly) NSInteger photoChunkCount;
/// Segundos desde el último trozo de la foto en curso (-1 si todavía no llega ninguno).
- (NSTimeInterval)secondsSinceLastPhotoChunk;
/// Palabra de activación de los lentes ("Hey Cyan"): los lentes la escuchan solos y avisan como si
/// se apretara el botón de voz. state: 1 activa, 0 apagada, -1 no se sabe (sin conexión o sin respuesta).
- (void)fetchVoiceWakeup:(void (^)(NSInteger state))completion NS_SWIFT_NAME(fetchVoiceWakeup(completion:));
- (void)setVoiceWakeupOn:(BOOL)on completion:(void (^)(BOOL ok))completion NS_SWIFT_NAME(setVoiceWakeup(on:completion:));

/// Prueba una función de los lentes (para descubrir qué hace cada una en estos lentes).
/// name: sonar, activacion_estado, activacion_on, activacion_off, uso_estado, uso_on, uso_off,
/// volumen, volumen_subir, volumen_bajar, ia_pensando, ia_hablando, ia_detener, config, version.
/// El resultado también queda en el registro.
- (void)runFeatureTest:(NSString *)name completion:(void (^)(NSString *result))completion NS_SWIFT_NAME(runFeatureTest(_:completion:));

/// Calidad de la foto de IA pedida desde la app: -1 = como antes (la del SDK), o de 0 (instantánea)
/// a 4 (más clara), los niveles de "claridad" de la app oficial para Bluetooth. El 5 ("detallada")
/// es para Wi-Fi: por Bluetooth la foto pesa 3–4 veces más y tarda 15–20 s, así que se usa 4.
@property (class, nonatomic) NSInteger aiPhotoQuality;
/// Manda a los lentes solo el ajuste de calidad (02 01 06 q q). Ojo: los lentes igual sacan una
/// foto con eso. NO si no hay canal.
- (BOOL)sendAIPhotoQualityOnly:(NSInteger)quality NS_SWIFT_NAME(sendAIPhotoQualityOnly(_:));
/// Saca una "foto de ajuste" con la calidad elegida (3 si está en "como antes") que NO se le
/// pregunta a la IA: los lentes recuerdan esa calidad y la foto del gesto vuelve a ser liviana.
/// NO si los lentes no están conectados.
- (BOOL)restoreFastPhotos;
/// Prueba varias combinaciones del comando de foto (02 01 06 <a> <b>) con fotos de ajuste que no
/// se le preguntan a la IA, una tras otra, y anota resolución, peso y tiempo de cada una.
/// Termina con una foto en la calidad elegida (para dejarla como la de la doble pulsación).
/// completion recibe el resumen (o un error) en el hilo principal.
- (void)runPhotoCalibration:(void (^)(NSString *summary))completion NS_SWIFT_NAME(runPhotoCalibration(completion:));
/// Prueba: toma una foto de IA con cualquier calidad (también fuera de 0–5), sin guardar el ajuste.
- (void)takeAIPhotoWithQuality:(NSInteger)quality NS_SWIFT_NAME(takeAIPhoto(quality:));
- (void)unbind;

@end

NS_ASSUME_NONNULL_END
