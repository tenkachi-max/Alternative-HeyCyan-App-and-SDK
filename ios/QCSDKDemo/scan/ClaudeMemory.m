//
//  ClaudeMemory.m
//

#import "ClaudeMemory.h"

NSString * const ClaudeMemoryChangedNotification = @"ClaudeMemoryChangedNotification";

static const NSUInteger kMaxItems      = 300;  // tope de recuerdos guardados
static const NSUInteger kPromptItems   = 40;   // los más recientes van en el prompt
static const NSUInteger kMaxTextLength = 500;

@interface ClaudeMemory ()
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *list;
@end

@implementation ClaudeMemory

+ (instancetype)shared {
    static ClaudeMemory *memory;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ memory = [[ClaudeMemory alloc] init]; });
    return memory;
}

- (instancetype)init {
    if ((self = [super init])) {
        _list = [NSMutableArray array];
        [self load];
    }
    return self;
}

- (NSURL *)fileURL {
    NSURL *docs = [[NSFileManager defaultManager] URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask].firstObject;
    return [docs URLByAppendingPathComponent:@"memoria.json"];
}

- (void)load {
    NSData *data = [NSData dataWithContentsOfURL:[self fileURL]];
    NSArray *raw = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![raw isKindOfClass:[NSArray class]]) return;
    for (NSDictionary *d in raw) {
        if (![d isKindOfClass:[NSDictionary class]] || ![d[@"texto"] isKindOfClass:[NSString class]]) continue;
        [self.list addObject:@{ @"id": [d[@"id"] isKindOfClass:[NSString class]] ? d[@"id"] : [NSUUID UUID].UUIDString,
                                @"texto": d[@"texto"],
                                @"fecha": [NSDate dateWithTimeIntervalSince1970:[d[@"fecha"] doubleValue]] }];
    }
}

- (void)save {
    NSMutableArray *raw = [NSMutableArray array];
    for (NSDictionary *d in self.list) {
        [raw addObject:@{ @"id": d[@"id"], @"texto": d[@"texto"], @"fecha": @([(NSDate *)d[@"fecha"] timeIntervalSince1970]) }];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:raw options:0 error:nil];
    // Se puede escribir con el iPhone bloqueado (después del primer desbloqueo).
    [data writeToURL:[self fileURL] options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:nil];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:ClaudeMemoryChangedNotification object:self];
    });
}

- (NSArray<NSDictionary *> *)items { return [self.list copy]; }

- (NSString *)addText:(NSString *)text {
    NSString *clean = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (clean.length > kMaxTextLength) clean = [clean substringToIndex:kMaxTextLength];
    NSString *identifier = [[NSUUID UUID].UUIDString substringToIndex:8].lowercaseString;
    [self.list insertObject:@{ @"id": identifier, @"texto": clean, @"fecha": [NSDate date] } atIndex:0];
    while (self.list.count > kMaxItems) [self.list removeLastObject];
    [self save];
    return identifier;
}

/// Sin tildes y en minúsculas, para comparar ("Estacioné" = "estacione").
- (NSString *)fold:(NSString *)s {
    return [s stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch
                                  locale:[NSLocale localeWithLocaleIdentifier:@"es_CL"]];
}

- (NSArray<NSDictionary *> *)search:(NSString *)query {
    NSString *q = [self fold:query];
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (NSString *w in [q componentsSeparatedByCharactersInSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]]) {
        if (w.length >= 3) [words addObject:w];  // ignora "el", "en", "la"…
    }
    if (words.count == 0 && q.length) [words addObject:q];
    NSMutableArray *scored = [NSMutableArray array];
    for (NSDictionary *item in self.list) {
        NSString *text = [self fold:item[@"texto"]];
        NSInteger hits = 0;
        for (NSString *w in words) {
            // Raíz corta para que "estacione" encuentre "estacionamiento".
            NSString *root = w.length > 6 ? [w substringToIndex:6] : w;
            if ([text containsString:root]) hits++;
        }
        if (hits) [scored addObject:@[@(hits), item]];
    }
    [scored sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        return [b[0] compare:a[0]];
    }];
    NSMutableArray *result = [NSMutableArray array];
    for (NSArray *pair in scored) [result addObject:pair[1]];
    return result;
}

- (BOOL)removeId:(NSString *)identifier {
    for (NSUInteger i = 0; i < self.list.count; i++) {
        if ([self.list[i][@"id"] isEqualToString:identifier]) {
            [self.list removeObjectAtIndex:i];
            [self save];
            return YES;
        }
    }
    return NO;
}

- (void)removeAll {
    [self.list removeAllObjects];
    [self save];
}

- (NSString *)exportText {
    NSMutableArray *raw = [NSMutableArray array];
    for (NSDictionary *d in self.list) {
        [raw addObject:@{ @"texto": d[@"texto"], @"fecha": @([(NSDate *)d[@"fecha"] timeIntervalSince1970]) }];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"memoria_lentes_ia": raw } options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
}

- (NSInteger)importText:(NSString *)text {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSArray *raw = [json isKindOfClass:[NSDictionary class]] ? json[@"memoria_lentes_ia"] : nil;
    if (![raw isKindOfClass:[NSArray class]]) return -1;
    NSMutableSet *existing = [NSMutableSet set];
    for (NSDictionary *d in self.list) [existing addObject:d[@"texto"]];
    NSInteger added = 0;
    for (NSDictionary *d in raw) {
        if (![d isKindOfClass:[NSDictionary class]] || ![d[@"texto"] isKindOfClass:[NSString class]]) continue;
        if ([existing containsObject:d[@"texto"]]) continue;
        [existing addObject:d[@"texto"]];
        [self.list addObject:@{ @"id": [[NSUUID UUID].UUIDString substringToIndex:8].lowercaseString,
                                @"texto": d[@"texto"],
                                @"fecha": [NSDate dateWithTimeIntervalSince1970:[d[@"fecha"] doubleValue]] }];
        added++;
    }
    // El más reciente primero, como siempre.
    [self.list sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"fecha"] compare:a[@"fecha"]];
    }];
    while (self.list.count > kMaxItems) [self.list removeLastObject];
    if (added) [self save];
    return added;
}

- (NSString *)spokenDate:(NSDate *)date {
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"es_CL"];
    f.dateFormat = @"EEEE d 'de' MMMM, HH:mm";
    return [f stringFromDate:date];
}

- (NSString *)promptBlock {
    if (self.list.count == 0) return nil;
    NSMutableString *s = [NSMutableString stringWithString:
        @"Memoria personal: cosas que la persona te pidió recordar (la más reciente primero; entre paréntesis, cuándo y su id). "
         "Úsalas cuando sirvan para responder. Si dos se contradicen, vale la más reciente.\n"];
    NSUInteger n = MIN(kPromptItems, self.list.count);
    for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *item = self.list[i];
        [s appendFormat:@"- %@ (%@; id %@)\n", item[@"texto"], [self spokenDate:item[@"fecha"]], item[@"id"]];
    }
    if (self.list.count > n) {
        [s appendFormat:@"Hay %lu recuerdos más antiguos: búscalos con buscar_memoria si hace falta.\n", (unsigned long)(self.list.count - n)];
    }
    return s;
}

@end
