//
//  LensSpeechPlayer.h
//  Reproduce la voz del asistente pasada por un ecualizador, un compresor y un
//  limitador pensados para los parlantes pequeños de los lentes: corta graves que
//  no pueden reproducir, realza la zona de la voz (2–4 kHz) y sube el volumen
//  percibido sin saturar.
//
//  Tiene una cola de frases: el motor de audio se arma una sola vez y cada frase
//  nueva se genera mientras suena la anterior, sin cortes entre una y otra.
//

#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LensSpeechPlayer : NSObject

+ (instancetype)shared;

/// Procesar la voz para los lentes (por defecto sí).
@property (class, nonatomic) BOOL enhancedVoice;
/// Velocidad de la voz: 0.8 (lenta) a 1.3 (rápida). Por defecto 1.0.
@property (class, nonatomic) float speechRateFactor;
/// Volumen extra en dB, de 0 a 10. Por defecto 4.
@property (class, nonatomic) float extraVolumeDB;
/// Realce de claridad (agudos de la voz) en dB, de 0 a 9. Por defecto 5.
@property (class, nonatomic) float clarityDB;

@property (nonatomic, readonly) BOOL isSpeaking;

/// Para el Registro de eventos (frases que no se pudieron generar, cambios de ruta…).
@property (nonatomic, copy, nullable) void (^logHandler)(NSString *line);

/// Dice una frase. completion(YES) cuando terminó de sonar; completion(NO) si falló
/// (quien llama debe usar el sintetizador normal). Si se llama a stop no se llama.
- (void)speak:(AVSpeechUtterance *)utterance
       leadIn:(NSTimeInterval)leadIn
   completion:(void (^)(BOOL played))completion NS_SWIFT_NAME(speak(_:leadIn:completion:));

/// Empieza una cola de frases (corta lo que estuviera sonando). Las frases se agregan
/// con enqueue: y la cola se cierra con finishQueue. completion(YES, @[]) cuando sonó
/// todo. completion(NO, frases) si la voz optimizada dejó de funcionar: "frases" son
/// las que no alcanzaron a sonar y quien llama las dice con la voz normal (si la
/// primera frase falla, son todas). Si se llama a stop no se llama.
- (void)beginQueueWithLeadIn:(NSTimeInterval)leadIn
                  completion:(void (^)(BOOL ok, NSArray<AVSpeechUtterance *> *unspoken))completion;
/// Agrega una frase al final de la cola. Se ignora si no hay una cola abierta.
- (void)enqueue:(AVSpeechUtterance *)utterance;
/// No vendrán más frases: completion se llama cuando termine de sonar lo que queda.
- (void)finishQueue;

- (void)stop;

@end

NS_ASSUME_NONNULL_END
