//
//  ClaudeTools.m
//

#import "ClaudeTools.h"
#import <UIKit/UIKit.h>
#import <EventKit/EventKit.h>
#import <CoreLocation/CoreLocation.h>
#import <MapKit/MapKit.h>
#import "GlassesHub.h"
#import "ClaudeMemory.h"
#import "GlassesLocator.h"
#import "ReminderAnnouncer.h"

typedef void (^LocationCompletion)(CLLocation *location, NSString *error);

@interface ClaudeTools () <CLLocationManagerDelegate>
@property (nonatomic, strong) EKEventStore *store;
@property (nonatomic, strong) CLLocationManager *locationManager;
@property (nonatomic, strong) NSMutableArray<LocationCompletion> *locationWaiters;
@property (nonatomic, assign) BOOL processingPending;
/// Último guardar_memoria de la IA y último recuerdo que la app guardó sola por un recordatorio.
@property (nonatomic, strong) NSDate *lastMemorySaveAt;
@property (nonatomic, copy) NSString *autoMemoryId;
@property (nonatomic, strong) NSDate *autoMemoryAt;
- (void)processPending;
@end

@implementation ClaudeTools

+ (instancetype)shared {
    static ClaudeTools *tools;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ tools = [[ClaudeTools alloc] init]; });
    return tools;
}

- (instancetype)init {
    if ((self = [super init])) {
        _store = [[EKEventStore alloc] init];
        _locationWaiters = [NSMutableArray array];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        // Lo que quedó pendiente con el iPhone bloqueado se guarda al desbloquear o al abrir la app.
        [nc addObserver:self selector:@selector(processPending) name:UIApplicationProtectedDataDidBecomeAvailable object:nil];
        [nc addObserver:self selector:@selector(processPending) name:UIApplicationDidBecomeActiveNotification object:nil];
    }
    return self;
}

static NSString * const kUrgentRemindersKey = @"LentesRecordatoriosUrgentes";

+ (BOOL)urgentReminders {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kUrgentRemindersKey];
    return v ? [v boolValue] : YES;
}

+ (void)setUrgentReminders:(BOOL)on { [[NSUserDefaults standardUserDefaults] setBool:on forKey:kUrgentRemindersKey]; }

- (void)setUp {
    [UNUserNotificationCenter currentNotificationCenter].delegate = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [self processPending]; });
}

- (void)log:(NSString *)line {
    [[GlassesHub shared] logEvent:[@"Herramientas: " stringByAppendingString:line]];
}

- (BOOL)inBackground {
    return [UIApplication sharedApplication].applicationState != UIApplicationStateActive;
}

#pragma mark - Notificaciones

/// Deja una notificación en el iPhone. Con url, al tocarla se abre esa dirección (por ejemplo, Mapas).
- (void)postNotificationTitle:(NSString *)title body:(NSString *)body url:(nullable NSString *)url
                   completion:(nullable void (^)(BOOL posted))completion {
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                          completionHandler:^(BOOL granted, NSError *error) {
        if (!granted) {
            if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO); });
            return;
        }
        UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
        content.title = title;
        content.body = body;
        content.sound = [UNNotificationSound defaultSound];
        if (url) content.userInfo = @{ @"abrir_url": url };
        UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:[NSUUID UUID].UUIDString content:content trigger:nil];
        [center addNotificationRequest:request withCompletionHandler:^(NSError *addError) {
            if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(addError == nil); });
        }];
    }];
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
didReceiveNotificationResponse:(UNNotificationResponse *)response
         withCompletionHandler:(void (^)(void))completionHandler {
    NSString *url = response.notification.request.content.userInfo[@"abrir_url"];
    if ([url isKindOfClass:[NSString class]] && [NSURL URLWithString:url]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[UIApplication sharedApplication] openURL:[NSURL URLWithString:url] options:@{} completionHandler:nil];
        });
    }
    completionHandler();
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
    // Llegó la hora de un recordatorio con la app abierta: decirlo por los lentes al tiro.
    if ([notification.request.identifier hasPrefix:@"recordatorio-"]) [[ReminderAnnouncer shared] check];
    completionHandler(UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionSound);
}

#pragma mark - Pendientes (iPhone bloqueado)

- (NSURL *)pendingURL {
    NSURL *docs = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    return [docs URLByAppendingPathComponent:@"pendientes.json"];
}

- (NSMutableArray<NSDictionary *> *)loadPending {
    NSData *data = [NSData dataWithContentsOfURL:[self pendingURL]];
    NSArray *list = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [list isKindOfClass:[NSArray class]] ? [list mutableCopy] : [NSMutableArray array];
}

- (void)savePending:(NSArray<NSDictionary *> *)list {
    NSData *data = [NSJSONSerialization dataWithJSONObject:list options:0 error:nil];
    // Debe poder escribirse con el iPhone bloqueado (después del primer desbloqueo).
    [data writeToURL:[self pendingURL] options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:nil];
}

/// iOS no deja guardar en Recordatorios o Calendario con el iPhone bloqueado: se guarda después.
- (NSString *)queueTool:(NSString *)name input:(NSDictionary *)input what:(NSString *)what {
    NSMutableArray *list = [self loadPending];
    [list addObject:@{ @"herramienta": name, @"input": input ?: @{} }];
    [self savePending:list];
    [self log:[NSString stringWithFormat:@"iPhone bloqueado: %@ quedó pendiente", what]];
    return [NSString stringWithFormat:@"El iPhone está bloqueado y iOS no deja guardar %@ ahora. Quedó pendiente y se guardará automáticamente apenas la persona desbloquee el iPhone (le llegará una notificación). Díselo en una frase.", what];
}

- (void)processPending {
    if (self.processingPending || ![UIApplication sharedApplication].isProtectedDataAvailable) return;
    NSMutableArray<NSDictionary *> *list = [self loadPending];
    if (list.count == 0) return;
    self.processingPending = YES;
    [self savePending:@[]];
    [self runPending:list index:0];
}

- (void)runPending:(NSArray<NSDictionary *> *)list index:(NSUInteger)i {
    if (i >= list.count) { self.processingPending = NO; return; }
    NSDictionary *item = list[i];
    NSString *name = [item[@"herramienta"] isKindOfClass:[NSString class]] ? item[@"herramienta"] : @"";
    NSDictionary *input = [item[@"input"] isKindOfClass:[NSDictionary class]] ? item[@"input"] : @{};
    [self runTool:name input:input completion:^(NSString *result, BOOL isError) {
        [self log:[NSString stringWithFormat:@"pendiente %@: %@", name, result]];
        [self postNotificationTitle:isError ? @"No se pudo guardar lo pendiente" : @"Listo, quedó guardado"
                               body:result url:nil completion:nil];
        [self runPending:list index:i + 1];
    }];
}

/// nil si se puede usar Recordatorios/Calendario; si no, el motivo para Claude.
- (NSString *)accessProblem:(EKEntityType)type {
    EKAuthorizationStatus status = [EKEventStore authorizationStatusForEntityType:type];
    if (status == EKAuthorizationStatusNotDetermined && [self inBackground]) {
        return type == EKEntityTypeReminder
            ? @"Falta dar permiso para Recordatorios y con la app cerrada iOS no puede pedirlo. La persona debe abrir la app y pedirlo una vez ahí."
            : @"Falta dar permiso para el Calendario y con la app cerrada iOS no puede pedirlo. La persona debe abrir la app y pedirlo una vez ahí.";
    }
    return nil;
}

#pragma mark - Definiciones para la API

- (NSArray<NSDictionary *> *)toolDefinitions {
    return @[
        @{ @"name": @"crear_recordatorio",
           @"description": @"Crea un recordatorio en la app Recordatorios del iPhone. Úsala cuando la persona diga anota, apunta, agrega, guarda, recuérdame o algo parecido. La app lo guarda también en la memoria personal sola. Si lo anotado describe algo de la foto, incluye en las notas lo importante que se ve (textos, códigos, cantidades, modelos).",
           @"input_schema": @{
               @"type": @"object",
               @"properties": @{
                   @"titulo": @{ @"type": @"string", @"description": @"Texto corto y claro del recordatorio." },
                   @"notas": @{ @"type": @"string", @"description": @"Detalle opcional." },
                   @"fecha_hora": @{ @"type": @"string", @"description": @"Opcional. Cuándo avisar, en hora local, formato yyyy-MM-ddTHH:mm:ss (o yyyy-MM-dd si no hay hora)." } },
               @"required": @[ @"titulo" ] } },

        @{ @"name": @"crear_evento_calendario",
           @"description": @"Agrega un evento al Calendario del iPhone. Úsala solo si la persona lo pide o acepta cuando le preguntas si quiere agregarlo al calendario.",
           @"input_schema": @{
               @"type": @"object",
               @"properties": @{
                   @"titulo": @{ @"type": @"string" },
                   @"inicio": @{ @"type": @"string", @"description": @"Inicio en hora local, formato yyyy-MM-ddTHH:mm:ss (o yyyy-MM-dd si es de todo el día)." },
                   @"duracion_minutos": @{ @"type": @"integer", @"description": @"Duración; por defecto 60." },
                   @"todo_el_dia": @{ @"type": @"boolean" },
                   @"ubicacion": @{ @"type": @"string" },
                   @"notas": @{ @"type": @"string" } },
               @"required": @[ @"titulo", @"inicio" ] } },

        @{ @"name": @"buscar_lugares_cercanos",
           @"description": @"Busca lugares cerca de la ubicación actual de la persona usando Apple Maps (farmacias, bancos, supermercados, sucursales, restaurantes, direcciones). Devuelve nombre, dirección y distancia, ordenados del más cercano al más lejano.",
           @"input_schema": @{
               @"type": @"object",
               @"properties": @{
                   @"consulta": @{ @"type": @"string", @"description": @"Qué buscar, por ejemplo 'farmacia', 'Chilexpress', 'cajero BancoEstado'." } },
               @"required": @[ @"consulta" ] } },

        @{ @"name": @"abrir_ruta",
           @"description": @"Abre Apple Maps con la ruta hacia un destino. Úsala solo cuando la persona pida ir a un lugar, que la lleves o indicaciones para llegar.",
           @"input_schema": @{
               @"type": @"object",
               @"properties": @{
                   @"destino": @{ @"type": @"string", @"description": @"Dirección o nombre del lugar." },
                   @"modo": @{ @"type": @"string", @"enum": @[ @"caminando", @"auto", @"transporte" ] } },
               @"required": @[ @"destino" ] } },

        @{ @"name": @"ubicacion_lentes",
           @"description": @"Dice dónde y cuándo se desconectaron los lentes por última vez (la app guarda la ubicación del iPhone en ese momento). Úsala cuando la persona pregunte dónde dejó sus lentes o dónde están. Si quiere ir a buscarlos, usa abrir_ruta con las coordenadas que entrega.",
           @"input_schema": @{ @"type": @"object", @"properties": @{} } },

        @{ @"name": @"foto_hd",
           @"description": @"Saca una foto en alta resolución (8 megapíxeles) con la cámara de los lentes, la baja por Wi-Fi y te la entrega para que la mires. Tarda unos 20 a 40 segundos. Úsala cuando la persona pida mirar algo en alta calidad o con más detalle, o cuando la foto que tienes no alcance para leer texto chico (etiquetas, menús, documentos). Antes de usarla, avisa en una frase corta que vas a sacar una foto en alta calidad y que tarda unos segundos.",
           @"input_schema": @{ @"type": @"object", @"properties": @{} } },

        @{ @"name": @"buscar_grabaciones",
           @"description": @"Busca en las grabaciones de audio que la persona hizo con los lentes (reuniones, clases, conversaciones, notas de voz): devuelve título, fecha, resumen y la transcripción. Úsala cuando pregunte qué se dijo, qué se acordó o qué quedó pendiente en una grabación, reunión o clase. Sin consulta, entrega las más recientes.",
           @"input_schema": @{
               @"type": @"object",
               @"properties": @{ @"consulta": @{ @"type": @"string", @"description": @"Palabras clave (tema, persona, lugar). Vacío para las más recientes." } } } },

        @{ @"name": @"guardar_memoria",
           @"description": @"Guarda en la memoria personal algo que la persona quiere que recuerdes (dónde estacionó, dónde dejó algo, un dato, una preferencia). Úsala cuando diga recuerda que, acuérdate de, no olvides que, o algo parecido. Escribe el dato completo y claro, en tercera persona, con el lugar y los detalles (por ejemplo: Estacionó en el nivel -2, sector B, del mall). Si es algo que se ve en la foto, incluye lo importante que se ve.",
           @"input_schema": @{
               @"type": @"object",
               @"properties": @{ @"texto": @{ @"type": @"string", @"description": @"El dato a recordar, completo." } },
               @"required": @[ @"texto" ] } },

        @{ @"name": @"buscar_memoria",
           @"description": @"Busca en la memoria personal. Úsala cuando pregunte algo que te pidió recordar (dónde estacioné, qué te dije de…) y no esté en la lista de la memoria que ya tienes.",
           @"input_schema": @{
               @"type": @"object",
               @"properties": @{ @"consulta": @{ @"type": @"string", @"description": @"Palabras clave, por ejemplo: estacionamiento auto." } },
               @"required": @[ @"consulta" ] } },

        @{ @"name": @"borrar_memoria",
           @"description": @"Borra de la memoria personal. Úsala cuando diga olvida, borra o ya no recuerdes algo. Usa el id si lo tienes; si no, la consulta. Usa todo=true solo si pide borrar toda la memoria.",
           @"input_schema": @{
               @"type": @"object",
               @"properties": @{
                   @"id": @{ @"type": @"string", @"description": @"El id del recuerdo (viene en la lista de la memoria)." },
                   @"consulta": @{ @"type": @"string", @"description": @"Palabras clave del recuerdo a borrar." },
                   @"todo": @{ @"type": @"boolean", @"description": @"true para borrar toda la memoria." } } } },
    ];
}

- (NSString *)statusForTool:(NSString *)name {
    if ([name isEqualToString:@"crear_recordatorio"]) return @"Creando recordatorio…";
    if ([name isEqualToString:@"crear_evento_calendario"]) return @"Agregando al calendario…";
    if ([name isEqualToString:@"buscar_lugares_cercanos"]) return @"Buscando lugares cercanos…";
    if ([name isEqualToString:@"abrir_ruta"]) return @"Abriendo Mapas…";
    if ([name isEqualToString:@"guardar_memoria"]) return @"Guardando en la memoria…";
    if ([name isEqualToString:@"buscar_grabaciones"]) return @"Buscando en tus grabaciones…";
    if ([name isEqualToString:@"foto_hd"]) return @"Sacando una foto en alta calidad…";
    if ([name isEqualToString:@"ubicacion_lentes"]) return @"Buscando dónde quedaron los lentes…";
    if ([name isEqualToString:@"buscar_memoria"]) return @"Buscando en la memoria…";
    if ([name isEqualToString:@"borrar_memoria"]) return @"Borrando de la memoria…";
    return @"Trabajando…";
}

- (void)runTool:(NSString *)name input:(NSDictionary *)input completion:(void (^)(NSString *, BOOL))completion {
    void (^done)(NSString *, BOOL) = ^(NSString *result, BOOL isError) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(result ?: @"", isError); });
    };
    if (![input isKindOfClass:[NSDictionary class]]) input = @{};

    if ([name isEqualToString:@"crear_recordatorio"]) {
        // Todo recordatorio queda también en la memoria (a veces la IA solo creaba el recordatorio
        // y después "¿qué te pedí recordar?" no lo encontraba). Al guardar los pendientes del
        // iPhone bloqueado no se repite: ya se guardó cuando se pidió.
        BOOL replay = self.processingPending;
        [self createReminder:input completion:^(NSString *result, BOOL isError) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (isError || replay) { done(result, isError); return; }
                done([self alsoRemember:input result:result], NO);
            });
        }];
    } else if ([name isEqualToString:@"crear_evento_calendario"]) {
        [self createEvent:input completion:done];
    } else if ([name isEqualToString:@"buscar_lugares_cercanos"]) {
        [self searchPlaces:input completion:done];
    } else if ([name isEqualToString:@"abrir_ruta"]) {
        [self openRoute:input completion:done];
    } else if ([name isEqualToString:@"foto_hd"]) {
        void (^capture)(void (^)(NSData *, NSString *)) = self.hdPhotoCapture;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!capture) { done(@"La foto HD no está disponible en esta versión.", YES); return; }
            capture(^(NSData *jpeg, NSString *message) {
                self.pendingToolImage = jpeg;
                done(message, jpeg == nil);
            });
        });
    } else if ([name isEqualToString:@"buscar_grabaciones"]) {
        NSString *query = [self stringFrom:input key:@"consulta"];
        NSString *(^search)(NSString *) = self.recordingSearch;
        dispatch_async(dispatch_get_main_queue(), ^{
            done(search ? search(query) : @"Las grabaciones no están disponibles.", search == nil);
        });
    } else if ([name isEqualToString:@"ubicacion_lentes"]) {
        BOOL connected = [GlassesHub shared].state == QCStateConnected;
        done([[GlassesLocator shared] describeForAssistant:connected], NO);
    } else if ([name isEqualToString:@"guardar_memoria"] || [name isEqualToString:@"buscar_memoria"] ||
               [name isEqualToString:@"borrar_memoria"]) {
        [self memoryTool:name input:input completion:done];
    } else {
        done([NSString stringWithFormat:@"Herramienta desconocida: %@", name], YES);
    }
}

#pragma mark - Utilidades

- (NSString *)stringFrom:(NSDictionary *)input key:(NSString *)key {
    id v = input[key];
    return [v isKindOfClass:[NSString class]] ? [v stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] : @"";
}

/// Devuelve la fecha y si incluye hora.
- (NSDate *)parseDate:(NSString *)text hasTime:(BOOL *)hasTime {
    if (text.length == 0) return nil;
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = [NSTimeZone localTimeZone];
    NSArray *withTime = @[ @"yyyy-MM-dd'T'HH:mm:ss", @"yyyy-MM-dd'T'HH:mm", @"yyyy-MM-dd HH:mm:ss", @"yyyy-MM-dd HH:mm" ];
    for (NSString *fmt in withTime) {
        f.dateFormat = fmt;
        NSDate *d = [f dateFromString:text];
        if (d) { if (hasTime) *hasTime = YES; return d; }
    }
    f.dateFormat = @"yyyy-MM-dd";
    NSDate *d = [f dateFromString:[text substringToIndex:MIN((NSUInteger)10, text.length)]];
    if (d) { if (hasTime) *hasTime = NO; return d; }
    return nil;
}

- (NSString *)spokenDate:(NSDate *)date withTime:(BOOL)withTime {
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"es_CL"];
    f.dateFormat = withTime ? @"EEEE d 'de' MMMM 'a las' HH:mm" : @"EEEE d 'de' MMMM";
    return [f stringFromDate:date];
}

- (void)requestAccess:(EKEntityType)type completion:(void (^)(BOOL granted))completion {
    void (^finish)(BOOL, NSError *) = ^(BOOL granted, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(granted); });
    };
    // Si ya hay permiso, no volver a pedirlo (en segundo plano el pedido puede fallar).
    EKAuthorizationStatus status = [EKEventStore authorizationStatusForEntityType:type];
    BOOL granted = status == EKAuthorizationStatusAuthorized;  // en iOS 17 es "acceso total"
    if (@available(iOS 17.0, *)) {
        if (type == EKEntityTypeEvent && status == EKAuthorizationStatusWriteOnly) granted = YES;
    }
    if (granted) { finish(YES, nil); return; }
    if (@available(iOS 17.0, *)) {
        if (type == EKEntityTypeReminder) {
            [self.store requestFullAccessToRemindersWithCompletion:finish];
        } else {
            [self.store requestFullAccessToEventsWithCompletion:finish];
        }
    } else {
        [self.store requestAccessToEntityType:type completion:finish];
    }
}

#pragma mark - Recordatorios

- (void)createReminder:(NSDictionary *)input completion:(void (^)(NSString *, BOOL))done {
    NSString *title = [self stringFrom:input key:@"titulo"];
    if (title.length == 0) { done(@"Falta el título del recordatorio.", YES); return; }
    NSString *notes = [self stringFrom:input key:@"notas"];
    NSString *when = [self stringFrom:input key:@"fecha_hora"];
    NSString *problem = [self accessProblem:EKEntityTypeReminder];
    if (problem) { done(problem, YES); return; }
    if (![UIApplication sharedApplication].isProtectedDataAvailable) {
        done([self queueTool:@"crear_recordatorio" input:input what:[NSString stringWithFormat:@"el recordatorio \"%@\"", title]], NO);
        return;
    }

    [self requestAccess:EKEntityTypeReminder completion:^(BOOL granted) {
        if (!granted) {
            done(@"No hay permiso para usar Recordatorios. La persona debe activarlo en Ajustes > Lentes > Recordatorios.", YES);
            return;
        }
        EKReminder *reminder = [EKReminder reminderWithEventStore:self.store];
        reminder.title = title;
        if (notes.length) reminder.notes = notes;
        reminder.calendar = self.store.defaultCalendarForNewReminders;
        if (!reminder.calendar) { done(@"No hay una lista de recordatorios disponible.", YES); return; }

        BOOL hasTime = NO;
        NSDate *date = [self parseDate:when hasTime:&hasTime];
        // Urgente: la alarma la da la app (traspasa No molestar) en vez de Recordatorios.
        BOOL urgent = date && hasTime && ClaudeTools.urgentReminders && [date timeIntervalSinceNow] > 0;
        if (date) {
            NSCalendarUnit units = NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay;
            if (hasTime) units |= NSCalendarUnitHour | NSCalendarUnitMinute;
            reminder.dueDateComponents = [[NSCalendar currentCalendar] components:units fromDate:date];
            if (hasTime && !urgent) [reminder addAlarm:[EKAlarm alarmWithAbsoluteDate:date]];
        }

        NSError *error = nil;
        if (![self.store saveReminder:reminder commit:YES error:&error]) {
            if (![UIApplication sharedApplication].isProtectedDataAvailable) {
                done([self queueTool:@"crear_recordatorio" input:input what:[NSString stringWithFormat:@"el recordatorio \"%@\"", title]], NO);
                return;
            }
            done([NSString stringWithFormat:@"No se pudo guardar el recordatorio: %@", error.localizedDescription], YES);
            return;
        }
        NSString *result = date
            ? [NSString stringWithFormat:@"Recordatorio creado: \"%@\" para el %@.", title, [self spokenDate:date withTime:hasTime]]
            : [NSString stringWithFormat:@"Recordatorio creado: \"%@\" (sin fecha).", title];
        if (urgent) [self scheduleUrgentAlert:title notes:notes date:date reminder:reminder];
        if (date && hasTime && reminder.calendarItemIdentifier) {
            [[ReminderAnnouncer shared] addReminderWithIdentifier:reminder.calendarItemIdentifier title:title notes:notes date:date];
        }
        done(result, NO);
    }];
}

/// Aviso "urgente" de la app a la hora del recordatorio. Si no hay permiso de notificaciones, se
/// le pone la alarma normal al recordatorio (como antes) para que igual avise.
- (void)scheduleUrgentAlert:(NSString *)title notes:(NSString *)notes date:(NSDate *)date reminder:(EKReminder *)reminder {
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    void (^fallback)(NSString *) = ^(NSString *why) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [reminder addAlarm:[EKAlarm alarmWithAbsoluteDate:date]];
            [self.store saveReminder:reminder commit:YES error:nil];
            [self log:[NSString stringWithFormat:@"aviso urgente no disponible (%@): se usa la alarma de Recordatorios", why]];
        });
    };
    [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                          completionHandler:^(BOOL granted, NSError *error) {
        if (!granted) { fallback(@"notificaciones desactivadas"); return; }
        UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
        content.title = title;
        content.body = notes.length ? notes : @"Recordatorio de Lentes IA";
        content.sound = [UNNotificationSound defaultSound];
        content.interruptionLevel = UNNotificationInterruptionLevelTimeSensitive;
        content.userInfo = @{ @"abrir_url": @"x-apple-reminderkit://" };
        NSDateComponents *when = [[NSCalendar currentCalendar] components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay |
                                  NSCalendarUnitHour | NSCalendarUnitMinute fromDate:date];
        UNCalendarNotificationTrigger *trigger = [UNCalendarNotificationTrigger triggerWithDateMatchingComponents:when repeats:NO];
        NSString *identifier = [@"recordatorio-" stringByAppendingString:reminder.calendarItemIdentifier ?: [NSUUID UUID].UUIDString];
        UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:identifier content:content trigger:trigger];
        [center addNotificationRequest:request withCompletionHandler:^(NSError *addError) {
            if (addError) { fallback(addError.localizedDescription); return; }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self log:[NSString stringWithFormat:@"aviso urgente programado: \"%@\" para %@", title, [self spokenDate:date withTime:YES]]];
            });
        }];
    }];
}

#pragma mark - Calendario

- (void)createEvent:(NSDictionary *)input completion:(void (^)(NSString *, BOOL))done {
    NSString *title = [self stringFrom:input key:@"titulo"];
    NSString *startText = [self stringFrom:input key:@"inicio"];
    BOOL hasTime = NO;
    NSDate *start = [self parseDate:startText hasTime:&hasTime];
    if (title.length == 0 || !start) { done(@"Faltan el título o una fecha de inicio válida.", YES); return; }

    NSInteger minutes = 60;
    if ([input[@"duracion_minutos"] respondsToSelector:@selector(integerValue)]) {
        NSInteger m = [input[@"duracion_minutos"] integerValue];
        if (m > 0) minutes = m;
    }
    BOOL allDay = !hasTime;
    if ([input[@"todo_el_dia"] respondsToSelector:@selector(boolValue)] && [input[@"todo_el_dia"] boolValue]) allDay = YES;
    NSString *location = [self stringFrom:input key:@"ubicacion"];
    NSString *notes = [self stringFrom:input key:@"notas"];
    NSString *problem = [self accessProblem:EKEntityTypeEvent];
    if (problem) { done(problem, YES); return; }
    if (![UIApplication sharedApplication].isProtectedDataAvailable) {
        done([self queueTool:@"crear_evento_calendario" input:input what:[NSString stringWithFormat:@"el evento \"%@\"", title]], NO);
        return;
    }

    [self requestAccess:EKEntityTypeEvent completion:^(BOOL granted) {
        if (!granted) {
            done(@"No hay permiso para usar el Calendario. La persona debe activarlo en Ajustes > Lentes > Calendarios.", YES);
            return;
        }
        EKEvent *event = [EKEvent eventWithEventStore:self.store];
        event.title = title;
        event.calendar = self.store.defaultCalendarForNewEvents;
        if (!event.calendar) { done(@"No hay un calendario disponible.", YES); return; }
        event.allDay = allDay;
        event.startDate = start;
        event.endDate = allDay ? start : [start dateByAddingTimeInterval:minutes * 60];
        if (location.length) event.location = location;
        if (notes.length) event.notes = notes;
        if (!allDay) [event addAlarm:[EKAlarm alarmWithRelativeOffset:-15 * 60]];

        NSError *error = nil;
        if (![self.store saveEvent:event span:EKSpanThisEvent commit:YES error:&error]) {
            if (![UIApplication sharedApplication].isProtectedDataAvailable) {
                done([self queueTool:@"crear_evento_calendario" input:input what:[NSString stringWithFormat:@"el evento \"%@\"", title]], NO);
                return;
            }
            done([NSString stringWithFormat:@"No se pudo guardar el evento: %@", error.localizedDescription], YES);
            return;
        }
        done([NSString stringWithFormat:@"Evento \"%@\" agregado al calendario para el %@.", title, [self spokenDate:start withTime:!allDay]], NO);
    }];
}

#pragma mark - Ubicación

- (void)currentLocation:(LocationCompletion)completion {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.locationWaiters addObject:[completion copy]];
        if (self.locationWaiters.count > 1) return; // ya hay una consulta en curso

        if (!self.locationManager) {
            self.locationManager = [[CLLocationManager alloc] init];
            self.locationManager.delegate = self;
            self.locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters;
        }
        CLAuthorizationStatus status = self.locationManager.authorizationStatus;
        if (status == kCLAuthorizationStatusNotDetermined) {
            [self.locationManager requestWhenInUseAuthorization];
        } else if (status == kCLAuthorizationStatusDenied || status == kCLAuthorizationStatusRestricted) {
            [self finishLocation:nil error:@"No hay permiso de ubicación. La persona debe activarlo en Ajustes > Lentes > Ubicación."];
            return;
        } else {
            [self.locationManager requestLocation];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (self.locationWaiters.count) {
                CLLocation *last = self.locationManager.location;
                [self finishLocation:last error:last ? nil : @"No se pudo obtener la ubicación a tiempo."];
            }
        });
    });
}

- (void)finishLocation:(CLLocation *)location error:(NSString *)error {
    NSArray<LocationCompletion> *waiters = [self.locationWaiters copy];
    [self.locationWaiters removeAllObjects];
    for (LocationCompletion c in waiters) c(location, error);
}

- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {
    if (self.locationWaiters.count == 0) return;
    CLAuthorizationStatus status = manager.authorizationStatus;
    if (status == kCLAuthorizationStatusAuthorizedWhenInUse || status == kCLAuthorizationStatusAuthorizedAlways) {
        [manager requestLocation];
    } else if (status == kCLAuthorizationStatusDenied || status == kCLAuthorizationStatusRestricted) {
        [self finishLocation:nil error:@"La persona no dio permiso de ubicación."];
    }
}

- (void)locationManager:(CLLocationManager *)manager didUpdateLocations:(NSArray<CLLocation *> *)locations {
    if (self.locationWaiters.count == 0) return;
    [self finishLocation:locations.lastObject error:nil];
}

- (void)locationManager:(CLLocationManager *)manager didFailWithError:(NSError *)error {
    if (self.locationWaiters.count == 0) return;
    CLLocation *last = manager.location;
    [self finishLocation:last error:last ? nil : [NSString stringWithFormat:@"Error de ubicación: %@", error.localizedDescription]];
}

#pragma mark - Lugares cercanos

- (NSString *)spokenDistance:(CLLocationDistance)meters {
    if (meters < 1000) return [NSString stringWithFormat:@"%ld metros", (long)(round(meters / 10.0) * 10)];
    return [NSString stringWithFormat:@"%.1f kilómetros", meters / 1000.0];
}

- (void)searchPlaces:(NSDictionary *)input completion:(void (^)(NSString *, BOOL))done {
    NSString *query = [self stringFrom:input key:@"consulta"];
    if (query.length == 0) { done(@"Falta qué buscar.", YES); return; }

    [self currentLocation:^(CLLocation *here, NSString *error) {
        if (!here) {
            NSString *message = error ?: @"No se pudo obtener la ubicación.";
            if ([self inBackground] && self.locationManager.authorizationStatus == kCLAuthorizationStatusAuthorizedWhenInUse) {
                message = [message stringByAppendingString:@" Con la app cerrada, iOS no entrega la ubicación si el permiso es \"Al usar la app\". Para que funcione con la app cerrada, la persona debe cambiarlo a \"Siempre\" en Ajustes del iPhone, en la app de los lentes, Ubicación."];
            }
            done(message, YES);
            return;
        }

        MKLocalSearchRequest *request = [[MKLocalSearchRequest alloc] init];
        request.naturalLanguageQuery = query;
        request.region = MKCoordinateRegionMakeWithDistance(here.coordinate, 5000, 5000);

        MKLocalSearch *search = [[MKLocalSearch alloc] initWithRequest:request];
        [search startWithCompletionHandler:^(MKLocalSearchResponse *response, NSError *searchError) {
            if (searchError || response.mapItems.count == 0) {
                done([NSString stringWithFormat:@"No encontré resultados cercanos para \"%@\".", query], NO);
                return;
            }
            NSArray<MKMapItem *> *items = [response.mapItems sortedArrayUsingComparator:^NSComparisonResult(MKMapItem *a, MKMapItem *b) {
                CLLocationDistance da = [a.placemark.location distanceFromLocation:here];
                CLLocationDistance db = [b.placemark.location distanceFromLocation:here];
                return da < db ? NSOrderedAscending : (da > db ? NSOrderedDescending : NSOrderedSame);
            }];
            NSMutableString *result = [NSMutableString stringWithFormat:@"Resultados cerca de la ubicación actual para \"%@\":\n", query];
            NSUInteger count = MIN((NSUInteger)5, items.count);
            for (NSUInteger i = 0; i < count; i++) {
                MKMapItem *item = items[i];
                CLLocationDistance d = [item.placemark.location distanceFromLocation:here];
                NSString *address = item.placemark.title ?: @"(sin dirección)";
                [result appendFormat:@"%lu. %@ — %@ — a %@\n", (unsigned long)(i + 1), item.name ?: @"(sin nombre)", address, [self spokenDistance:d]];
            }
            done(result, NO);
        }];
    }];
}

#pragma mark - Memoria personal

- (NSString *)describeMemory:(NSDictionary *)item {
    return [NSString stringWithFormat:@"%@ (guardado el %@; id %@)", item[@"texto"],
            [[ClaudeMemory shared] spokenDate:item[@"fecha"]], item[@"id"]];
}

/// Guarda en la memoria el recordatorio recién creado, salvo que la IA ya haya usado
/// guardar_memoria en esta misma pregunta. Devuelve el resultado para la IA con el aviso.
- (NSString *)alsoRemember:(NSDictionary *)input result:(NSString *)result {
    if (self.lastMemorySaveAt && -[self.lastMemorySaveAt timeIntervalSinceNow] < 90) {
        return [result stringByAppendingString:@" (Ya está también en la memoria.)"];
    }
    NSString *title = [self stringFrom:input key:@"titulo"];
    if (title.length == 0) return result;
    NSString *notes = [self stringFrom:input key:@"notas"];
    NSString *when = [self stringFrom:input key:@"fecha_hora"];
    NSMutableString *text = [NSMutableString stringWithFormat:@"Recordatorio: %@", title];
    if (notes.length > 0) [text appendFormat:@" (%@)", notes];
    if (when.length > 0) {
        BOOL hasTime = NO;
        NSDate *date = [self parseDate:when hasTime:&hasTime];
        if (date) {
            if (hasTime) {
                [text appendFormat:@", para el %@", [[ClaudeMemory shared] spokenDate:date]];
            } else {
                NSDateFormatter *f = [[NSDateFormatter alloc] init];
                f.locale = [NSLocale localeWithLocaleIdentifier:@"es_CL"];
                f.dateFormat = @"EEEE d 'de' MMMM";
                [text appendFormat:@", para el %@", [f stringFromDate:date]];
            }
        }
    }
    self.autoMemoryId = [[ClaudeMemory shared] addText:text];
    self.autoMemoryAt = [NSDate date];
    [self log:@"recordatorio guardado también en la memoria"];
    return [result stringByAppendingString:@" También quedó guardado en la memoria personal (no hace falta usar guardar_memoria)."];
}

- (void)memoryTool:(NSString *)name input:(NSDictionary *)input completion:(void (^)(NSString *, BOOL))done {
    ClaudeMemory *memory = [ClaudeMemory shared];
    if ([name isEqualToString:@"guardar_memoria"]) {
        NSString *text = [self stringFrom:input key:@"texto"];
        if (text.length == 0) { done(@"Falta qué recordar.", YES); return; }
        self.lastMemorySaveAt = [NSDate date];
        // Si la app ya guardó sola el recordatorio de esta pregunta, se cambia por lo que escribió la
        // IA (que suele traer más detalle) para no tenerlo dos veces.
        if (self.autoMemoryId && self.autoMemoryAt && -[self.autoMemoryAt timeIntervalSinceNow] < 90) {
            [memory removeId:self.autoMemoryId];
            [self log:@"la memoria del recordatorio se reemplazó por la que guardó la IA"];
        }
        self.autoMemoryId = nil;
        NSString *identifier = [memory addText:text];
        done([NSString stringWithFormat:@"Guardado en la memoria (id %@): %@", identifier, text], NO);
        return;
    }
    if ([name isEqualToString:@"buscar_memoria"]) {
        NSString *query = [self stringFrom:input key:@"consulta"];
        NSArray *found = [memory search:query];
        if (found.count == 0) {
            done([NSString stringWithFormat:@"No hay nada en la memoria sobre \"%@\" (%lu recuerdos en total).", query,
                  (unsigned long)memory.items.count], NO);
            return;
        }
        NSMutableString *result = [NSMutableString stringWithString:@"En la memoria:\n"];
        for (NSDictionary *item in [found subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)8, found.count))]) {
            [result appendFormat:@"- %@\n", [self describeMemory:item]];
        }
        done(result, NO);
        return;
    }
    // borrar_memoria
    if ([input[@"todo"] respondsToSelector:@selector(boolValue)] && [input[@"todo"] boolValue]) {
        NSUInteger count = memory.items.count;
        [memory removeAll];
        done([NSString stringWithFormat:@"Se borró toda la memoria (%lu recuerdos).", (unsigned long)count], NO);
        return;
    }
    NSString *identifier = [self stringFrom:input key:@"id"];
    if (identifier.length) {
        for (NSDictionary *item in memory.items) {
            if ([item[@"id"] isEqualToString:identifier] && [memory removeId:identifier]) {
                done([NSString stringWithFormat:@"Borrado de la memoria: %@", item[@"texto"]], NO);
                return;
            }
        }
    }
    NSString *query = [self stringFrom:input key:@"consulta"];
    NSArray *found = query.length ? [memory search:query] : @[];
    if (found.count == 1) {
        NSDictionary *item = found.firstObject;
        [memory removeId:item[@"id"]];
        done([NSString stringWithFormat:@"Borrado de la memoria: %@", item[@"texto"]], NO);
    } else if (found.count > 1) {
        NSMutableString *result = [NSMutableString stringWithString:@"Hay varios recuerdos parecidos; no se borró nada. Pregunta cuál borrar y vuelve a llamar con su id:\n"];
        for (NSDictionary *item in [found subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)6, found.count))]) {
            [result appendFormat:@"- %@\n", [self describeMemory:item]];
        }
        done(result, NO);
    } else {
        done(@"No encontré ese recuerdo en la memoria.", YES);
    }
}

#pragma mark - Rutas

- (void)openRoute:(NSDictionary *)input completion:(void (^)(NSString *, BOOL))done {
    NSString *destination = [self stringFrom:input key:@"destino"];
    if (destination.length == 0) { done(@"Falta el destino.", YES); return; }
    NSString *mode = [self stringFrom:input key:@"modo"];
    NSString *flag = @"w";
    if ([mode isEqualToString:@"auto"]) flag = @"d";
    else if ([mode isEqualToString:@"transporte"]) flag = @"r";

    // Sin & = + ni # sin codificar: un destino como "Av. Grecia & Macul" rompía la dirección.
    NSMutableCharacterSet *allowed = [[NSCharacterSet URLQueryAllowedCharacterSet] mutableCopy];
    [allowed removeCharactersInString:@"&=+#?"];
    NSString *encoded = [destination stringByAddingPercentEncodingWithAllowedCharacters:allowed];
    NSURL *url = encoded ? [NSURL URLWithString:[NSString stringWithFormat:@"https://maps.apple.com/?daddr=%@&dirflg=%@", encoded, flag]] : nil;
    if (!url) { done(@"No se pudo armar la ruta hacia ese destino.", YES); return; }

    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self inBackground]) {
            // iOS no deja abrir otra app desde segundo plano: se deja una notificación que abre la ruta.
            [self postNotificationTitle:[NSString stringWithFormat:@"Ruta a %@", destination]
                                   body:@"Toca aquí para abrir la ruta en Mapas."
                                    url:url.absoluteString
                             completion:^(BOOL posted) {
                done(posted
                     ? [NSString stringWithFormat:@"La app está en segundo plano y iOS no deja abrir Mapas desde ahí, así que se dejó una notificación en el iPhone: al tocarla se abre la ruta hacia %@. Díselo en una frase.", destination]
                     : @"No se pudo abrir Mapas porque la app está en segundo plano, y las notificaciones de la app están desactivadas. La persona debe abrir la app y volver a pedirlo, o activar las notificaciones.", !posted);
            }];
            return;
        }
        [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:^(BOOL success) {
            done(success ? [NSString stringWithFormat:@"Se abrió Apple Maps con la ruta hacia %@.", destination]
                         : @"No se pudo abrir Apple Maps.", !success);
        }];
    });
}

@end
