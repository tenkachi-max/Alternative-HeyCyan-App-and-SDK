//
//  LensSpeechPlayer.h
//  Reproduce la voz del asistente pasada por un ecualizador, un compresor y un
//  limitador pensados para los parlantes pequeños de los lentes: corta graves que
//  no pueden reproducir, realza la zona de la voz (2–4 kHz) y sube el volumen
//  percibido sin saturar.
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

/// Dice la frase. completion(YES) cuando terminó de sonar; completion(NO) si falló
/// (quien llama debe usar el sintetizador normal). Si se llama a stop no se llama.
- (void)speak:(AVSpeechUtterance *)utterance
       leadIn:(NSTimeInterval)leadIn
   completion:(void (^)(BOOL played))completion NS_SWIFT_NAME(speak(_:leadIn:completion:));

- (void)stop;

@end

NS_ASSUME_NONNULL_END
