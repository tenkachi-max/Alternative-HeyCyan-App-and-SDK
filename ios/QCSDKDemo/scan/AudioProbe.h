//
//  AudioProbe.h
//  Prueba de diagnóstico: ¿los lentes pueden mandar la voz como datos (sin usar el
//  micrófono de iOS)? Revisa tres caminos mientras la persona habla:
//   1. iAP2 (ExternalAccessory): el canal que usan otros lentes para mandar audio.
//   2. Bluetooth LE: cuenta los datos de TODOS los canales (también los que el SDK ignora).
//   3. El modo "reconocimiento de voz" del SDK de los lentes.
//  Al final arma un informe que también queda en el Registro de eventos.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AudioProbe : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) BOOL running;

/// progress: instrucción para la persona y segundos que quedan del paso (en el hilo principal).
/// completion: el informe completo, listo para copiar.
- (void)startWithProgress:(void (^)(NSString *step, NSInteger secondsLeft))progress
               completion:(void (^)(NSString *report))completion NS_SWIFT_NAME(start(progress:completion:));

/// Corta la prueba y deja todo como estaba.
- (void)cancel;

/// YES si la última prueba guardó audio que se pudo decodificar como voz.
@property (nonatomic, readonly) BOOL hasCapture;
/// Reproduce (por los lentes o el iPhone) el audio decodificado en la última prueba.
- (void)playLastCapture;

@end

NS_ASSUME_NONNULL_END
