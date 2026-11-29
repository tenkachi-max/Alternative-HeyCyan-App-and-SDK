//
//  AppUI.h
//  Colores y piezas visuales compartidas (tema oscuro).
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface AppUI : NSObject

+ (UIColor *)background;     // negro
+ (UIColor *)card;           // gris muy oscuro de las tarjetas
+ (UIColor *)cardBorder;     // borde sutil
+ (UIColor *)accent;         // celeste del botón principal
+ (UIColor *)textPrimary;
+ (UIColor *)textSecondary;

/// Vista tipo tarjeta redondeada.
+ (UIView *)cardView;

/// Botón principal celeste con forma de píldora.
+ (UIButton *)primaryButtonWithTitle:(NSString *)title;

/// Botón secundario (tarjeta) con forma de píldora.
+ (UIButton *)secondaryButtonWithTitle:(NSString *)title;

/// Título de sección ("Descubrimiento").
+ (UILabel *)sectionLabel:(NSString *)text;

/// Mosaico cuadrado con ícono SF Symbol y texto.
+ (UIControl *)tileWithSymbol:(NSString *)symbol title:(NSString *)title;

/// Aplica el tema oscuro a barras de navegación y pestañas.
+ (void)applyGlobalAppearance;

@end

NS_ASSUME_NONNULL_END
