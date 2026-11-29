//
//  GlassesHub.h
//  Punto central de conexión con los lentes: estado, batería y fotos de IA.
//

#import <Foundation/Foundation.h>
#import "QCCentralManager.h"

NS_ASSUME_NONNULL_BEGIN

/// Se publica cada vez que cambia el estado, la batería o llega una foto.
extern NSString * const GlassesHubDidChangeNotification;

@interface GlassesHub : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) QCState state;
@property (nonatomic, readonly) NSInteger battery;      // -1 si no se sabe
@property (nonatomic, readonly) BOOL charging;
@property (nonatomic, readonly, nullable) NSString *deviceName;

/// Registro de señales recibidas de los lentes (diagnóstico), más reciente primero.
@property (nonatomic, readonly) NSArray<NSString *> *eventLog;
- (void)clearEventLog;

/// Vuelve a tomar los delegados del SDK (llamar en viewWillAppear de cada pantalla).
- (void)claimDelegates;
- (void)refreshBattery;
/// Pide a los lentes una foto de IA (igual que el gesto de los lentes).
- (void)takeAIPhoto;
- (void)unbind;

@end

NS_ASSUME_NONNULL_END
