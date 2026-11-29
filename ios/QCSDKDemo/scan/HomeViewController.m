//
//  HomeViewController.m
//

#import "HomeViewController.h"
#import "AppUI.h"
#import "GlassesHub.h"
#import "ClaudeBridge.h"
#import "AssistantViewController.h"
#import "QCScanViewController.h"
#import "ViewController.h"

@interface HomeViewController () <UICollectionViewDataSource, UICollectionViewDelegate>
@property (nonatomic, strong) UILabel *deviceLabel;
@property (nonatomic, strong) UILabel *claudeStatusLabel;
@property (nonatomic, strong) UIButton *mainButton;
@property (nonatomic, strong) UICollectionView *galleryView;
@property (nonatomic, strong) UIStackView *galleryEmptyView;
@property (nonatomic, strong) NSArray<NSDictionary *> *captures;
@end

@implementation HomeViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [AppUI background];
    self.navigationController.navigationBarHidden = YES;

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    [self.view addSubview:scroll];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 18;
    [scroll addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:12],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24],
        [stack.leadingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.trailingAnchor constant:-16],
    ]];

    // Lentes
    UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:110 weight:UIImageSymbolWeightThin];
    UIImageView *glasses = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"eyeglasses" withConfiguration:cfg]];
    glasses.tintColor = [UIColor colorWithWhite:0.55 alpha:1];
    glasses.contentMode = UIViewContentModeScaleAspectFit;
    [glasses.heightAnchor constraintEqualToConstant:130].active = YES;
    [stack addArrangedSubview:glasses];

    self.deviceLabel = [[UILabel alloc] init];
    self.deviceLabel.textAlignment = NSTextAlignmentCenter;
    self.deviceLabel.textColor = [AppUI textSecondary];
    self.deviceLabel.font = [UIFont systemFontOfSize:15];
    [stack addArrangedSubview:self.deviceLabel];

    self.mainButton = [AppUI primaryButtonWithTitle:@"Agregar dispositivo"];
    [self.mainButton addTarget:self action:@selector(mainButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:self.mainButton];

    self.claudeStatusLabel = [[UILabel alloc] init];
    self.claudeStatusLabel.textAlignment = NSTextAlignmentCenter;
    self.claudeStatusLabel.textColor = [AppUI accent];
    self.claudeStatusLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    self.claudeStatusLabel.numberOfLines = 2;
    self.claudeStatusLabel.hidden = YES;
    [stack addArrangedSubview:self.claudeStatusLabel];

    // Galería
    UIView *galleryCard = [AppUI cardView];
    [galleryCard.heightAnchor constraintEqualToConstant:210].active = YES;
    UILabel *galleryTitle = [AppUI sectionLabel:@"Galería"];
    galleryTitle.font = [UIFont systemFontOfSize:18 weight:UIFontWeightSemibold];
    [galleryCard addSubview:galleryTitle];

    UICollectionViewFlowLayout *layout = [[UICollectionViewFlowLayout alloc] init];
    layout.scrollDirection = UICollectionViewScrollDirectionHorizontal;
    layout.itemSize = CGSizeMake(120, 140);
    layout.minimumLineSpacing = 10;
    layout.sectionInset = UIEdgeInsetsMake(0, 14, 0, 14);
    self.galleryView = [[UICollectionView alloc] initWithFrame:CGRectZero collectionViewLayout:layout];
    self.galleryView.translatesAutoresizingMaskIntoConstraints = NO;
    self.galleryView.backgroundColor = [UIColor clearColor];
    self.galleryView.showsHorizontalScrollIndicator = NO;
    self.galleryView.dataSource = self;
    self.galleryView.delegate = self;
    [self.galleryView registerClass:[UICollectionViewCell class] forCellWithReuseIdentifier:@"captura"];
    [galleryCard addSubview:self.galleryView];

    UIImageView *emptyIcon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"photo.on.rectangle.angled"]];
    emptyIcon.tintColor = [AppUI textSecondary];
    emptyIcon.contentMode = UIViewContentModeScaleAspectFit;
    [emptyIcon.heightAnchor constraintEqualToConstant:44].active = YES;
    UILabel *emptyText = [[UILabel alloc] init];
    emptyText.text = @"No hay capturas recientes en tu galería.";
    emptyText.textColor = [AppUI textSecondary];
    emptyText.font = [UIFont systemFontOfSize:15];
    emptyText.textAlignment = NSTextAlignmentCenter;
    self.galleryEmptyView = [[UIStackView alloc] initWithArrangedSubviews:@[emptyIcon, emptyText]];
    self.galleryEmptyView.translatesAutoresizingMaskIntoConstraints = NO;
    self.galleryEmptyView.axis = UILayoutConstraintAxisVertical;
    self.galleryEmptyView.spacing = 12;
    [galleryCard addSubview:self.galleryEmptyView];

    [NSLayoutConstraint activateConstraints:@[
        [galleryTitle.topAnchor constraintEqualToAnchor:galleryCard.topAnchor constant:16],
        [galleryTitle.leadingAnchor constraintEqualToAnchor:galleryCard.leadingAnchor constant:16],
        [self.galleryView.topAnchor constraintEqualToAnchor:galleryTitle.bottomAnchor constant:12],
        [self.galleryView.leadingAnchor constraintEqualToAnchor:galleryCard.leadingAnchor],
        [self.galleryView.trailingAnchor constraintEqualToAnchor:galleryCard.trailingAnchor],
        [self.galleryView.bottomAnchor constraintEqualToAnchor:galleryCard.bottomAnchor constant:-14],
        [self.galleryEmptyView.centerXAnchor constraintEqualToAnchor:galleryCard.centerXAnchor],
        [self.galleryEmptyView.centerYAnchor constraintEqualToAnchor:galleryCard.centerYAnchor constant:14],
        [self.galleryEmptyView.leadingAnchor constraintGreaterThanOrEqualToAnchor:galleryCard.leadingAnchor constant:16],
    ]];
    [stack addArrangedSubview:galleryCard];

    // Descubrimiento
    UILabel *discover = [AppUI sectionLabel:@"Descubrimiento"];
    [stack setCustomSpacing:14 afterView:galleryCard];
    [stack addArrangedSubview:discover];

    NSArray *tiles = @[
        @[ @"mic", @"Preguntar", NSStringFromSelector(@selector(askTapped)) ],
        @[ @"camera.viewfinder", @"Foto con IA", NSStringFromSelector(@selector(photoTapped)) ],
        @[ @"stop.circle", @"Detener", NSStringFromSelector(@selector(stopTapped)) ],
        @[ @"checklist", @"Recordatorios", NSStringFromSelector(@selector(remindersTapped)) ],
        @[ @"calendar", @"Calendario", NSStringFromSelector(@selector(calendarTapped)) ],
        @[ @"wrench.and.screwdriver", @"Herramientas", NSStringFromSelector(@selector(toolsTapped)) ],
    ];
    UIStackView *row = nil;
    for (NSUInteger i = 0; i < tiles.count; i++) {
        if (i % 3 == 0) {
            row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.spacing = 12;
            row.distribution = UIStackViewDistributionFillEqually;
            [stack addArrangedSubview:row];
        }
        NSArray *t = tiles[i];
        UIControl *tile = [AppUI tileWithSymbol:t[0] title:t[1]];
        [tile addTarget:self action:NSSelectorFromString(t[2]) forControlEvents:UIControlEventTouchUpInside];
        [row addArrangedSubview:tile];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:GlassesHubDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:ClaudeBridgeEntriesNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(statusChanged:) name:ClaudeBridgeStatusNotification object:nil];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    [[GlassesHub shared] claimDelegates];
    [self refresh];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
}

#pragma mark - Estado

- (void)refresh {
    GlassesHub *hub = [GlassesHub shared];
    NSString *name = hub.deviceName.length ? hub.deviceName : @"Lentes";
    switch (hub.state) {
        case QCStateConnected: {
            NSString *bat = hub.battery >= 0 ? [NSString stringWithFormat:@" · Batería %ld%%%@", (long)hub.battery, hub.charging ? @" (cargando)" : @""] : @"";
            self.deviceLabel.text = [NSString stringWithFormat:@"%@ · Conectado%@", name, bat];
            [self.mainButton setTitle:@"Preguntar con foto" forState:UIControlStateNormal];
            self.mainButton.enabled = YES;
            self.mainButton.alpha = 1;
            break;
        }
        case QCStateConnecting:
            self.deviceLabel.text = [NSString stringWithFormat:@"%@ · Conectando…", name];
            [self.mainButton setTitle:@"Conectando…" forState:UIControlStateNormal];
            self.mainButton.enabled = NO;
            self.mainButton.alpha = 0.6;
            break;
        default:
            self.deviceLabel.text = @"Sin lentes conectados";
            [self.mainButton setTitle:@"Agregar dispositivo" forState:UIControlStateNormal];
            self.mainButton.enabled = YES;
            self.mainButton.alpha = 1;
            break;
    }

    NSMutableArray *withImage = [NSMutableArray array];
    for (NSDictionary *e in [ClaudeBridge shared].entries) {
        if (e[@"imagen"]) [withImage addObject:e];
    }
    self.captures = withImage;
    self.galleryEmptyView.hidden = withImage.count > 0;
    self.galleryView.hidden = withImage.count == 0;
    [self.galleryView reloadData];
}

- (void)statusChanged:(NSNotification *)note {
    NSString *status = note.userInfo[@"status"];
    self.claudeStatusLabel.text = status;
    self.claudeStatusLabel.hidden = status.length == 0;
}

#pragma mark - Acciones

- (void)mainButtonTapped {
    if ([GlassesHub shared].state == QCStateConnected) {
        [[GlassesHub shared] takeAIPhoto];
    } else {
        [self.navigationController pushViewController:[QCScanViewController new] animated:YES];
    }
}

- (void)askTapped     { [[ClaudeBridge shared] askWithoutImage]; }
- (void)stopTapped    { [[ClaudeBridge shared] stop]; }

- (void)photoTapped {
    if ([GlassesHub shared].state != QCStateConnected) {
        [self showMessage:@"Primero conecta los lentes."];
        return;
    }
    [[GlassesHub shared] takeAIPhoto];
}

- (void)remindersTapped {
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:@"x-apple-reminderkit://"] options:@{} completionHandler:nil];
}

- (void)calendarTapped {
    [[UIApplication sharedApplication] openURL:[NSURL URLWithString:@"calshow://"] options:@{} completionHandler:nil];
}

- (void)toolsTapped {
    [self.navigationController pushViewController:[ViewController new] animated:YES];
}

- (void)showMessage:(NSString *)text {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:nil message:text preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:a animated:YES completion:nil];
}

#pragma mark - Galería

- (NSInteger)collectionView:(UICollectionView *)collectionView numberOfItemsInSection:(NSInteger)section {
    return self.captures.count;
}

- (UICollectionViewCell *)collectionView:(UICollectionView *)collectionView cellForItemAtIndexPath:(NSIndexPath *)indexPath {
    UICollectionViewCell *cell = [collectionView dequeueReusableCellWithReuseIdentifier:@"captura" forIndexPath:indexPath];
    UIImageView *iv = (UIImageView *)[cell.contentView viewWithTag:10];
    if (!iv) {
        iv = [[UIImageView alloc] initWithFrame:cell.contentView.bounds];
        iv.tag = 10;
        iv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        iv.contentMode = UIViewContentModeScaleAspectFill;
        iv.clipsToBounds = YES;
        iv.layer.cornerRadius = 14;
        [cell.contentView addSubview:iv];
    }
    iv.image = [[ClaudeBridge shared] imageForEntry:self.captures[indexPath.item]];
    return cell;
}

- (void)collectionView:(UICollectionView *)collectionView didSelectItemAtIndexPath:(NSIndexPath *)indexPath {
    EntryDetailViewController *detail = [[EntryDetailViewController alloc] initWithEntry:self.captures[indexPath.item]];
    [self.navigationController pushViewController:detail animated:YES];
}

@end
