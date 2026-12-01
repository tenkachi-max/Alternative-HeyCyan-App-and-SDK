//
//  VoiceCorrections.m
//

#import "VoiceCorrections.h"

NSString * const VoiceCorrectionsChangedNotification = @"VoiceCorrectionsChangedNotification";

static const NSUInteger kMaxCorrections = 200;

@interface VoiceCorrections ()
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *list;
@end

@implementation VoiceCorrections

+ (instancetype)shared {
    static VoiceCorrections *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[VoiceCorrections alloc] init]; });
    return shared;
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
    return [docs URLByAppendingPathComponent:@"correcciones_voz.json"];
}

- (void)load {
    NSData *data = [NSData dataWithContentsOfURL:[self fileURL]];
    NSArray *raw = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![raw isKindOfClass:[NSArray class]]) return;
    for (NSDictionary *d in raw) {
        if (![d isKindOfClass:[NSDictionary class]] || ![d[@"de"] isKindOfClass:[NSString class]] ||
            ![d[@"a"] isKindOfClass:[NSString class]]) continue;
        [self.list addObject:@{ @"de": d[@"de"], @"a": d[@"a"],
                                @"fecha": [NSDate dateWithTimeIntervalSince1970:[d[@"fecha"] doubleValue]] }];
    }
}

- (void)save {
    NSMutableArray *raw = [NSMutableArray array];
    for (NSDictionary *d in self.list) {
        [raw addObject:@{ @"de": d[@"de"], @"a": d[@"a"], @"fecha": @([(NSDate *)d[@"fecha"] timeIntervalSince1970]) }];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:raw options:0 error:nil];
    [data writeToURL:[self fileURL] options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:nil];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:VoiceCorrectionsChangedNotification object:self];
    });
}

- (NSArray<NSDictionary *> *)items { return [self.list copy]; }

#pragma mark - Aprender

/// Palabras de una frase (sin puntuación al borde).
- (NSArray<NSString *> *)wordsOf:(NSString *)text {
    NSMutableArray *out = [NSMutableArray array];
    NSCharacterSet *trim = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    for (NSString *w in [text componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]) {
        NSString *clean = [w stringByTrimmingCharactersInSet:trim];
        if (clean.length) [out addObject:clean];
    }
    return out;
}

- (NSString *)fold:(NSString *)s {
    return [s stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:[NSLocale localeWithLocaleIdentifier:@"es_CL"]];
}

- (NSArray<NSString *> *)learnFrom:(NSString *)heard corrected:(NSString *)corrected {
    NSArray<NSString *> *a = [self wordsOf:heard], *b = [self wordsOf:corrected];
    NSUInteger n = a.count, m = b.count;
    if (n == 0 || m == 0) return @[];
    // Subsecuencia común más larga (sin distinguir mayúsculas) para encontrar los tramos cambiados.
    NSMutableArray<NSMutableArray<NSNumber *> *> *L = [NSMutableArray array];
    for (NSUInteger i = 0; i <= n; i++) {
        NSMutableArray *row = [NSMutableArray array];
        for (NSUInteger j = 0; j <= m; j++) [row addObject:@0];
        [L addObject:row];
    }
    for (NSInteger i = n - 1; i >= 0; i--) {
        for (NSInteger j = m - 1; j >= 0; j--) {
            L[i][j] = [[self fold:a[i]] isEqualToString:[self fold:b[j]]]
                ? @(L[i + 1][j + 1].integerValue + 1)
                : @(MAX(L[i + 1][j].integerValue, L[i][j + 1].integerValue));
        }
    }
    NSMutableArray<NSString *> *learned = [NSMutableArray array];
    NSMutableArray *fromRun = [NSMutableArray array], *toRun = [NSMutableArray array];
    void (^flush)(void) = ^{
        if (fromRun.count && toRun.count && fromRun.count <= 4 && toRun.count <= 4) {
            NSString *from = [fromRun componentsJoinedByString:@" "], *to = [toRun componentsJoinedByString:@" "];
            if (from.length >= 2 && ![[self fold:from] isEqualToString:[self fold:to]]) {
                [self addFrom:from to:to];
                [learned addObject:[NSString stringWithFormat:@"%@ → %@", from, to]];
            }
        }
        [fromRun removeAllObjects];
        [toRun removeAllObjects];
    };
    NSUInteger i = 0, j = 0;
    while (i < n || j < m) {
        if (i < n && j < m && [[self fold:a[i]] isEqualToString:[self fold:b[j]]]) {
            flush();  // solo cambió entre mayúsculas y minúsculas: no es un error de reconocimiento
            i++; j++;
        } else if (j < m && (i >= n || L[i][j + 1].integerValue >= L[i + 1][j].integerValue)) {
            [toRun addObject:b[j++]];
        } else {
            [fromRun addObject:a[i++]];
        }
    }
    flush();
    if (learned.count) [self save];
    return learned;
}

- (void)addFrom:(NSString *)from to:(NSString *)to {
    for (NSUInteger k = 0; k < self.list.count; k++) {
        if ([[self fold:self.list[k][@"de"]] isEqualToString:[self fold:from]]) { [self.list removeObjectAtIndex:k]; break; }
    }
    [self.list insertObject:@{ @"de": from, @"a": to, @"fecha": [NSDate date] } atIndex:0];
    while (self.list.count > kMaxCorrections) [self.list removeLastObject];
}

#pragma mark - Usar

- (NSString *)apply:(NSString *)text {
    if (text.length == 0 || self.list.count == 0) return text;
    NSMutableString *out = [text mutableCopy];
    // Primero las frases más largas, para que "nuño a" se cambie antes que "a".
    NSArray *sorted = [self.list sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) {
        return [@([y[@"de"] length]) compare:@([x[@"de"] length])];
    }];
    for (NSDictionary *c in sorted) {
        NSString *pattern = [NSString stringWithFormat:@"(?<![\\p{L}\\p{N}])%@(?![\\p{L}\\p{N}])",
                             [NSRegularExpression escapedPatternForString:c[@"de"]]];
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionCaseInsensitive error:nil];
        if (!re) continue;
        [re replaceMatchesInString:out options:0 range:NSMakeRange(0, out.length)
                      withTemplate:[NSRegularExpression escapedTemplateForString:c[@"a"]]];
    }
    return out;
}

- (NSArray<NSString *> *)preferredWords {
    NSMutableOrderedSet *words = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *c in self.list) {
        [words addObject:c[@"a"]];
        if (words.count >= 50) break;
    }
    return words.array;
}

- (void)removeAtIndex:(NSUInteger)index {
    if (index >= self.list.count) return;
    [self.list removeObjectAtIndex:index];
    [self save];
}

- (void)removeAll {
    [self.list removeAllObjects];
    [self save];
}

@end
