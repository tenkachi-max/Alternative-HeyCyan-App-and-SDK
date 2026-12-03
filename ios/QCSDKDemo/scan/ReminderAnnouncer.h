//
//  ReminderAnnouncer.h
//  Dice los recordatorios en voz alta por los lentes a su hora ("Recordatorio: comprar pan").
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface ReminderAnnouncer : NSObject

+ (instancetype)shared;

/// Ajustes → Asistente → "Decir los recordatorios por los lentes". Por defecto sí.
@property (class, nonatomic) BOOL enabled;

/// Empieza a vigilar (se llama al abrir la app).
- (void)start;

/// Un aviso con hora (recuerdo de la memoria con aviso).
- (void)addReminderWithIdentifier:(NSString *)identifier title:(NSString *)title notes:(nullable NSString *)notes date:(NSDate *)date;

/// Quita un aviso (se borró el recuerdo).
- (void)removeIdentifier:(NSString *)identifier;

/// Revisa si toca decir alguno (también al llegar una notificación de recordatorio).
- (void)check;

@end

NS_ASSUME_NONNULL_END
