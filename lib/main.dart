// lib/main.dart

import 'dart:io' show Platform;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'firebase_options.dart';
import 'package:cupertino_native_better/cupertino_native_better.dart'
    show CNTabBar, CNTabBarItem, CNSymbol, CNIconFit, CNTabBarRouteObserver;

// Screens
import 'screens/feed_screen.dart';
import 'screens/profile_screen.dart';
import 'screens/user_profile_screen.dart';
import 'screens/search_screen.dart';
import 'screens/upload_screen.dart';
import 'screens/messages_screen.dart';
import 'screens/edit_bio_page.dart';
import 'screens/edit_profile_screen.dart';
import 'screens/privacy_settings_screen.dart';
import 'screens/security_settings_screen.dart';
import 'screens/chat_screen.dart';
import 'screens/new_message_screen.dart';
import 'screens/no_internet_screen.dart';
import 'screens/welcome_screen.dart';
import 'screens/post_detail_screen.dart';

// Controllers
import 'controllers/profile_controller.dart';
import 'controllers/auth_controller.dart';
import 'controllers/chat_controller.dart';
import 'controllers/messages_controller.dart';
import 'controllers/new_message_controller.dart';
import 'controllers/connectivity_controller.dart';
import 'controllers/deep_link_controller.dart';
import 'controllers/post_controller.dart';
import 'controllers/upload_controller.dart';
import 'controllers/nav_bar_controller.dart';

// Services
import 'services/follow_service.dart';
import 'services/block_service.dart';
import 'services/cache_service.dart';
import 'services/app_links_service.dart';
import 'services/metrics_service.dart';
import 'services/event_bus.dart';
import 'services/unread_service.dart';
import 'services/media_service.dart';
import 'services/push_notifications_service.dart';
import 'services/auth_service.dart';
import 'services/status_bar_service.dart';

// Bindings
import 'bindings/messages_binding.dart';
import 'bindings/new_message_binding.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  StatusBarService().setDarkStatusBar();

  // ⚡ Проверка видимости постов каждые 100 мс (по умолчанию 500 мс):
  // видео стартует заметно быстрее после остановки на посте
  VisibilityDetectorController.instance.updateInterval =
      const Duration(milliseconds: 100);

  await GoogleFonts.pendingFonts([GoogleFonts.pacifico()]);

  PaintingBinding.instance.imageCache.maximumSize = 100;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 150 << 20;

  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  await GetStorage.init();

  await _initializeServices();

  FlutterError.onError = (details) {
    FirebaseCrashlytics.instance.recordFlutterFatalError(details);
  };

  ui.PlatformDispatcher.instance.onError = (error, stack) {
    FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
    return true;
  };

  runApp(MyApp());
}

Future<void> _initializeServices() async {
  Get.put(EventBus(), permanent: true);

  await Get.putAsync(() async => BlockService(), permanent: true);
  await Get.putAsync(() async => CacheService(), permanent: true);

  Get.put(ConnectivityController(), permanent: true);
  Get.put(DeepLinkController(), permanent: true);

  await Get.putAsync(() async {
    final service = AppLinksService();
    await service.init();
    return service;
  }, permanent: true);

  Get.put(FollowService(), permanent: true);
  Get.put(PostController(), permanent: true);
  Get.put(MediaService(), permanent: true);
  Get.put(UploadController(), permanent: true);
  Get.put(MetricsService(), permanent: true);
  Get.put(UnreadService(), permanent: true);
  Get.put(AuthService(), permanent: true);
  Get.put(NavBarController(), permanent: true);

  await PushNotificationsService().init();

  print('✅ All services initialized');
}

class MyApp extends StatelessWidget {
  MyApp({super.key});

  static final RouteObserver<PageRoute> routeObserver = RouteObserver<PageRoute>();

  @override
  Widget build(BuildContext context) {
    // Один шрифт на всех платформах (файлы в assets/fonts, см. pubspec.yaml)
    const String fontFamily = 'Onest';

    return GetMaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Foviox',
      defaultTransition: Transition.cupertino,
      transitionDuration: const Duration(milliseconds: 300),
      unknownRoute: GetPage(
        name: '/not-found',
        page: () => const Scaffold(body: Center(child: Text('404'))),
      ),
      // CNTabBarRouteObserver: обязателен для нативной панели iOS 26
      // (прячет её под шторками и диалогами)
      navigatorObservers: [
        routeObserver,
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) CNTabBarRouteObserver(),
      ],
      builder: (context, child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: MediaQuery.textScalerOf(context)
                .clamp(minScaleFactor: 0.9, maxScaleFactor: 1.15),
            accessibleNavigation: false,
            disableAnimations: false,
            boldText: false,
            highContrast: false,
          ),
          child: ScrollConfiguration(
            behavior: _NoGlowScrollBehavior(),
            child: _ConnectivityWrapper(child: child!),
          ),
        );
      },
      theme: _fixTracking(_buildLightTheme(fontFamily)),
      darkTheme: _fixTracking(_buildDarkTheme(fontFamily)),
      themeMode: ThemeMode.light,
      home: const AuthWrapper(),
      getPages: [
        GetPage(name: '/welcome', page: () => WelcomeScreen()),
        GetPage(name: '/', page: () => const MainApp()),
        GetPage(name: '/profile', page: () => const ProfileScreen()),
        GetPage(name: '/user-profile/:userId', page: () {
          final userId = Get.parameters['userId'];
          if (userId == null) return const Scaffold(body: Center(child: Text('User not found')));
          return UserProfileScreen(userId: userId);
        }),
        GetPage(name: '/edit-bio', page: () => EditBioPage(currentBio: '')),
        GetPage(name: '/edit-profile', page: () {
          final controller = Get.find<ProfileController>();
          return EditProfileScreen(
            currentUsername: controller.username.value,
            currentBio: controller.bio.value,
            currentAvatarUrl: controller.avatarUrl.value,
          );
        }),
        GetPage(name: '/privacy-settings', page: () => const PrivacySettingsScreen()),
        GetPage(name: '/security-settings', page: () => const SecuritySettingsScreen()),
        GetPage(name: '/messages', page: () {
          final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
          if (uid.isEmpty) return const Scaffold(body: Center(child: Text('Please login')));
          return MessagesScreen(currentUserId: uid);
        }, binding: MessagesBinding()),
        GetPage(name: '/upload', page: () => UploadScreen()),
        GetPage(name: '/search', page: () => const SearchScreen()),
        GetPage(name: '/feed', page: () => FeedScreen()),
        GetPage(name: '/chat', page: () {
          final args = Get.arguments;
          if (args == null || args['chatId'] == null) {
            return _buildErrorScreen('Invalid chat data');
          }
          return ChatScreen(
            chatId: args['chatId'] ?? '',
            otherUserId: args['otherUserId'] ?? '',
            otherUserName: args['otherUserName'] ?? 'User',
            otherUserAvatar: args['otherUserAvatar'] ?? '',
            otherUserIsVerified: args['otherUserIsVerified'] ?? false,
            currentUserId: args['currentUserId'] ?? '',
            isGroup: args['isGroup'] ?? false,
            groupName: args['groupName'] ?? '',
          );
        }, binding: BindingsBuilder(() {
          final args = Get.arguments;
          if (args != null && args['chatId'] != null) {
            Get.put(ChatController(), tag: args['chatId'], permanent: true);
          }
        })),
        GetPage(name: '/new-message', page: () {
          final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
          if (uid.isEmpty) return _buildErrorScreen('Please login');
          return NewMessageScreen(currentUserId: uid);
        }, binding: NewMessageBinding()),
        GetPage(name: '/post/:postId', page: () {
          final postId = Get.parameters['postId'];
          if (postId == null) return _buildErrorScreen('Post not found');
          return PostDetailScreen(postId: postId);
        }),
        GetPage(name: '/user/:userId', page: () {
          final userId = Get.parameters['userId'];
          if (userId == null) return const SizedBox.shrink();
          return UserProfileScreen(userId: userId);
        }),
      ],
    );
  }

  // Убираем разрядку Material 3 (она рассчитана на Roboto)
  ThemeData _fixTracking(ThemeData theme) {
    final t = theme.textTheme;
    TextStyle? fix(TextStyle? style) => style?.copyWith(letterSpacing: 0);

    return theme.copyWith(
      textTheme: t.copyWith(
        displayLarge: fix(t.displayLarge),
        displayMedium: fix(t.displayMedium),
        displaySmall: fix(t.displaySmall),
        headlineLarge: fix(t.headlineLarge),
        headlineMedium: fix(t.headlineMedium),
        headlineSmall: fix(t.headlineSmall),
        titleLarge: fix(t.titleLarge),
        titleMedium: fix(t.titleMedium),
        titleSmall: fix(t.titleSmall),
        bodyLarge: fix(t.bodyLarge),
        bodyMedium: fix(t.bodyMedium),
        bodySmall: fix(t.bodySmall),
        labelLarge: fix(t.labelLarge),
        labelMedium: fix(t.labelMedium),
        labelSmall: fix(t.labelSmall),
      ),
    );
  }

  ThemeData _buildLightTheme(String? fontFamily) {
    return ThemeData(
      fontFamily: fontFamily,
      brightness: Brightness.light,
      scaffoldBackgroundColor: Colors.white,
      splashFactory: NoSplash.splashFactory,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      textSelectionTheme: const TextSelectionThemeData(
        cursorColor: Colors.black,
        selectionColor: Color(0x33000000),
        selectionHandleColor: Colors.black,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: Colors.black,
        linearTrackColor: Color(0x1A000000),
        circularTrackColor: Color(0x1A000000),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        elevation: 0,
        iconTheme: IconThemeData(color: Colors.black),
        titleTextStyle: TextStyle(fontFamily: 'Onest', color: Colors.black, fontSize: 20, fontWeight: FontWeight.w700),
      ),
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: Colors.black, fontSize: 16, fontWeight: FontWeight.w500, height: 1.4),
        bodyMedium: TextStyle(color: Colors.black, fontSize: 14, fontWeight: FontWeight.w400, height: 1.4),
        bodySmall: TextStyle(color: Colors.black, fontSize: 12, fontWeight: FontWeight.w400, height: 1.3),
        titleLarge: TextStyle(color: Colors.black, fontSize: 20, fontWeight: FontWeight.w700),
        titleMedium: TextStyle(color: Colors.black, fontSize: 18, fontWeight: FontWeight.w600),
        titleSmall: TextStyle(color: Colors.black, fontSize: 16, fontWeight: FontWeight.w600),
        labelLarge: TextStyle(color: Colors.black54, fontSize: 14, fontWeight: FontWeight.w500),
        labelMedium: TextStyle(color: Colors.black54, fontSize: 12, fontWeight: FontWeight.w500),
        labelSmall: TextStyle(color: Colors.black54, fontSize: 10, fontWeight: FontWeight.w400),
      ),
      primaryColor: Colors.black,
      cardColor: Colors.white,
      dividerColor: Colors.grey.shade300,
      hintColor: Colors.grey.shade600,
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          elevation: 0,
          textStyle: const TextStyle(fontFamily: 'Onest', fontWeight: FontWeight.w600, fontSize: 16),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: Colors.black,
          textStyle: const TextStyle(fontFamily: 'Onest', fontWeight: FontWeight.w500, fontSize: 14),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.grey.shade50,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade300),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.black),
        ),
        labelStyle: const TextStyle(color: Colors.black, fontSize: 14, fontWeight: FontWeight.w500),
        hintStyle: TextStyle(color: Colors.grey.shade600, fontSize: 14),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
    );
  }

  ThemeData _buildDarkTheme(String? fontFamily) {
    return ThemeData(
      fontFamily: fontFamily,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: Colors.black,
      splashFactory: NoSplash.splashFactory,
      splashColor: Colors.transparent,
      highlightColor: Colors.transparent,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      textSelectionTheme: const TextSelectionThemeData(
        cursorColor: Colors.white,
        selectionColor: Color(0x33FFFFFF),
        selectionHandleColor: Colors.white,
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: Colors.white,
        linearTrackColor: Color(0x1AFFFFFF),
        circularTrackColor: Color(0x1AFFFFFF),
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.black,
        elevation: 0,
        iconTheme: IconThemeData(color: Colors.white),
        titleTextStyle: TextStyle(fontFamily: 'Onest', color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700),
      ),
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w500, height: 1.4),
        bodyMedium: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w400, height: 1.4),
        bodySmall: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w400, height: 1.3),
        titleLarge: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700),
        titleMedium: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
        titleSmall: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600),
        labelLarge: TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w500),
        labelMedium: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.w500),
        labelSmall: TextStyle(color: Colors.white70, fontSize: 10, fontWeight: FontWeight.w400),
      ),
      primaryColor: Colors.white,
      cardColor: Colors.grey.shade900,
      dividerColor: Colors.grey.shade800,
      hintColor: Colors.grey.shade400,
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: Colors.black,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          elevation: 0,
          textStyle: const TextStyle(fontFamily: 'Onest', fontWeight: FontWeight.w600, fontSize: 16),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          textStyle: const TextStyle(fontFamily: 'Onest', fontWeight: FontWeight.w500, fontSize: 14),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.grey.shade800,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade700),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: Colors.grey.shade700),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Colors.white),
        ),
        labelStyle: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500),
        hintStyle: TextStyle(color: Colors.grey.shade400, fontSize: 14),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      ),
    );
  }

  Widget _buildErrorScreen(String message) {
    return const SizedBox.shrink();
  }
}

class _NoGlowScrollBehavior extends ScrollBehavior {
  @override
  Widget buildOverscrollIndicator(BuildContext context, Widget child, ScrollableDetails details) => child;
}

class _ConnectivityWrapper extends StatelessWidget {
  final Widget child;
  const _ConnectivityWrapper({required this.child});

  @override
  Widget build(BuildContext context) {
    return GetBuilder<ConnectivityController>(
      builder: (controller) => controller.hasInternet.value == false ? const NoInternetScreen() : child,
    );
  }
}

class AuthWrapper extends StatelessWidget {
  const AuthWrapper({super.key});

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<AuthController>()) Get.put(AuthController(), permanent: true);
    if (!Get.isRegistered<ProfileController>()) Get.put(ProfileController(), permanent: true);
    if (!Get.isRegistered<PostController>()) Get.put(PostController(), permanent: true);
    if (!Get.isRegistered<AuthService>()) Get.put(AuthService(), permanent: true);

    return Obx(() {
      final authController = Get.find<AuthController>();

      if (authController.isLoading.value && authController.firebaseUser.value == null) {
        return const Scaffold(
          backgroundColor: Colors.white,
          body: Center(
            child: CircularProgressIndicator(color: Colors.black),
          ),
        );
      }

      return const MainApp();
    });
  }
}

class MainApp extends StatefulWidget {
  const MainApp({super.key});

  @override
  State<MainApp> createState() => _MainAppState();
}

class _MainAppState extends State<MainApp> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  int _selectedIndex = 0;
  late final AuthController _authController;
  late final ProfileController _profileController;
  late final MessagesController _messagesController;
  late final UnreadService _unreadService;
  late final List<Widget> _screens;
  bool _isRefreshingFeed = false;
  bool _isRefreshingProfile = false;

  late AnimationController _scaleController;
  late Animation<double> _scaleAnimation;

  // ------------------------------------------------------------
  // Размеры панели (меняйте тут, если нужно ещё меньше/больше)
  // ------------------------------------------------------------
  static const double _iconSize = 24;      // было 28
  static const double _barHeight = 60;     // было 64
  static const double _pillWidth = 50;     // было 56
  static const double _pillHeight = 42;    // было 50
  static const double _plusCircle = 40;    // было 44

  // Тёмная тема только на вкладке «Лента»
  bool get _isDarkTab => _selectedIndex == 0;
  Color get _backgroundColor => _isDarkTab ? Colors.black : Colors.white;

  // iOS 26+ → нативное стекло Apple (CNTabBar), всё остальное → своя панель
  late final bool _useNativeGlass = _detectNativeGlass();

  static bool _detectNativeGlass() {
    if (kIsWeb || !Platform.isIOS) return false;
    // На iOS строка выглядит так: "Version 26.0 (Build 23A...)"
    final match =
        RegExp(r'Version (\d+)').firstMatch(Platform.operatingSystemVersion);
    final major = int.tryParse(match?.group(1) ?? '') ?? 0;
    return major >= 26;
  }

  // Если нативная панель стоит слишком высоко или низко, подкрутите это значение
  static const double _nativeBarExtraBottom = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    if (_useNativeGlass) {
      _precacheNativeIcons();
    }

    _authController = Get.find<AuthController>();
    _profileController = Get.find<ProfileController>();
    _unreadService = Get.find<UnreadService>();

    try {
      _messagesController = Get.find<MessagesController>();
    } catch (e) {
      _messagesController = Get.put(MessagesController(), permanent: true);
    }

    _screens = [
      const FeedScreen(),
      const SearchScreen(),
      const SizedBox.shrink(),
      MessagesScreen(currentUserId: _authController.firebaseUser.value?.uid ?? ''),
      const ProfileScreen(),
    ];

    _loadProfileData();

    ever(_authController.firebaseUser, (User? user) {
      if (user != null && mounted) {
        _profileController.loadUserData(user.uid);
        _updateMessagesScreen(user.uid);
        _messagesController.initializeMessages(user.uid);
      }
    });

    _scaleController = AnimationController(
      duration: const Duration(milliseconds: 600),
      vsync: this,
    );

    _scaleAnimation = TweenSequence<double>([
      TweenSequenceItem(tween: Tween<double>(begin: 1.0, end: 1.3), weight: 40),
      TweenSequenceItem(tween: Tween<double>(begin: 1.3, end: 0.95), weight: 30),
      TweenSequenceItem(tween: Tween<double>(begin: 0.95, end: 1.0), weight: 30),
    ]).animate(CurvedAnimation(parent: _scaleController, curve: Curves.easeInOut));
  }

  void _updateMessagesScreen(String userId) {
    setState(() => _screens[3] = MessagesScreen(currentUserId: userId));
  }

  Future<void> _loadProfileData() async {
    final userId = _authController.firebaseUser.value?.uid;
    if (userId != null && userId.isNotEmpty) {
      await _profileController.loadUserData(userId);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      final userId = _authController.firebaseUser.value?.uid;
      if (userId != null && userId.isNotEmpty) {
        _profileController.loadUserData(userId);
      }
    }
  }

  @override
  void dispose() {
    _scaleController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onItemTapped(int index) {
    Get.find<NavBarController>().reset();

    if (index == 2) {
      final authService = AuthService.instance;
      if (!authService.isLoggedIn) {
        authService.requireAuth();
        return;
      }
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => const UploadScreen(),
          fullscreenDialog: true,
        ),
      );
      return;
    }

    if (index == 0 && _selectedIndex == 0) {
      _refreshFeed();
      return;
    }

    if (index == 4 && _selectedIndex == 4) {
      _refreshProfile();
      return;
    }

    _scaleController.forward(from: 0.0);
    setState(() {
      _selectedIndex = index;
    });
  }

  Future<void> _refreshFeed() async {
    setState(() => _isRefreshingFeed = true);
    _screens[0] = FeedScreen(key: ValueKey('feed_screen_${DateTime.now().millisecondsSinceEpoch}'));
    await Future.delayed(const Duration(milliseconds: 800));
    if (mounted) setState(() => _isRefreshingFeed = false);
  }

  Future<void> _refreshProfile() async {
    if (_isRefreshingProfile) return;
    setState(() => _isRefreshingProfile = true);

    _screens[4] = const ProfileScreen();

    final userId = _authController.firebaseUser.value?.uid;
    if (userId != null && userId.isNotEmpty) {
      await Future.wait([
        _profileController.loadUserData(userId),
        _profileController.refreshPosts(userId),
      ]);
    }

    await Future.delayed(const Duration(milliseconds: 600));
    if (mounted) setState(() => _isRefreshingProfile = false);
  }

  bool _onGlobalScroll(ScrollNotification notification) {
    if (notification.metrics.axis == Axis.horizontal) return false;
    Get.find<NavBarController>().handleScroll(notification);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    // Статус-бар и системная навигация подстраиваются под вкладку
    final overlay = (_isDarkTab
            ? SystemUiOverlayStyle.light
            : SystemUiOverlayStyle.dark)
        .copyWith(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarContrastEnforced: false,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlay,
      child: Scaffold(
        backgroundColor: _backgroundColor,
        resizeToAvoidBottomInset: false,
        extendBody: true,
        body: Stack(
          children: [
            NotificationListener<ScrollNotification>(
              onNotification: _onGlobalScroll,
              child: IndexedStack(index: _selectedIndex, children: _screens),
            ),

            // Плавное прогрессивное размытие у нижнего края (только на тёмной ленте).
            // Высота: нижняя половина панели + отступ системной навигации
            if (_isDarkTab)
              Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: _ProgressiveBottomBlur(
                  height: 8 + _barHeight / 2 + MediaQuery.viewPaddingOf(context).bottom,
                ),
              ),
          ],
        ),
        bottomNavigationBar: _buildBottomBar(context),
      ),
    );
  }

  // ============================================================
  // 🔥 ГИБРИДНАЯ НИЖНЯЯ ПАНЕЛЬ
  // iOS 26+  → настоящее стекло Apple (нативный CNTabBar), 5 иконок
  // остальное → своя стеклянная панель (Android, iOS < 26), 5 иконок
  // ============================================================
  Widget _buildBottomBar(BuildContext context) {
    if (_useNativeGlass) return _buildNativeGlassBar(context);
    return _buildCustomGlassBar(context);
  }

  // ============================================================
  // 🍎 Пункты нативной панели: те же иконки Phosphor, что и на Android.
  // Контур у обычной иконки, заливка у активной. Иконки рисуются в картинки
  // (customIcon), поэтому размер задаёт iconSize, а не система.
  // ============================================================
  List<CNTabBarItem> _nativeTabItems({int? selected}) {
    final int sel = selected ?? _selectedIndex;
    IconData pick(int index, IconData outline, IconData fill) =>
        sel == index ? fill : outline;

    return [
      CNTabBarItem(
        customIcon: pick(0, _NavIcons.homeOutline, _NavIcons.homeFill),
        customIconFit: CNIconFit.emBox,
        semanticLabel: 'Home',
      ),
      CNTabBarItem(
        customIcon: pick(1, _NavIcons.searchOutline, _NavIcons.searchFill),
        customIconFit: CNIconFit.emBox,
        semanticLabel: 'Search',
      ),
      CNTabBarItem(
        customIcon: _NavIcons.plus,
        customIconFit: CNIconFit.emBox,
        semanticLabel: 'Create',
        onPressed: () => _onItemTapped(2),
      ),
      CNTabBarItem(
        customIcon: pick(3, _NavIcons.chatOutline, _NavIcons.chatFill),
        customIconFit: CNIconFit.emBox,
        semanticLabel: 'Messages',
      ),
      CNTabBarItem(
        customIcon: pick(4, _NavIcons.userOutline, _NavIcons.userFill),
        customIconFit: CNIconFit.emBox,
        semanticLabel: 'Profile',
      ),
    ];
  }

  /// Готовим картинки иконок заранее, чтобы при первом показе панели
  /// не было мигания запасной версией
  Future<void> _precacheNativeIcons() async {
    try {
      for (final int i in const [-1, 0, 1, 3, 4]) {
        await CNTabBar.precacheIcons(_nativeTabItems(selected: i), iconSize: _iconSize);
      }
    } catch (e) {
      print('⚠️ [NAV] precacheIcons failed: $e');
    }
  }

  // ============================================================
  // 🍎 НАТИВНОЕ СТЕКЛО iOS 26 (5 иконок в одной панели)
  // «+» в середине это пункт-действие (onPressed): он открывает экран загрузки
  // и никогда не становится выбранным.
  // Цвета невыбранных иконок задаёт сама система (Apple это не даёт менять).
  // Цвет выбранной и светлое/тёмное стекло переключаются по вкладке.
  // ============================================================
  Widget _buildNativeGlassBar(BuildContext context) {
    final bool isDark = _isDarkTab;

    final Widget bar = CNTabBar(
      items: _nativeTabItems(),
      currentIndex: _selectedIndex, // 0, 1, 3 или 4 (индекс «+» никогда не выбирается)
      onTap: _onItemTapped,
      iconSize: _iconSize,
      tint: isDark ? Colors.white : Colors.black,
    );

    // Светлое или тёмное стекло под текущую вкладку
    final Widget themedBar = CupertinoTheme(
      data: CupertinoTheme.of(context).copyWith(
        brightness: isDark ? Brightness.dark : Brightness.light,
      ),
      child: bar,
    );

    // Панель чуть уменьшается при скролле ленты вниз
    return Obx(() {
      final v = Get.find<NavBarController>().visibility.value;
      return AnimatedScale(
        scale: 0.85 + (0.15 * v),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.only(bottom: _nativeBarExtraBottom),
          child: themedBar,
        ),
      );
    });
  }

  // ============================================================
  // 🎨 САМОПИСНАЯ СТЕКЛЯННАЯ ПАНЕЛЬ (Android и iOS < 26), 5 иконок
  // ============================================================
  Widget _buildCustomGlassBar(BuildContext context) {
    final bool isDark = _isDarkTab;
    final double barWidth = MediaQuery.of(context).size.width - 48;
    final double itemWidth = barWidth / 5;
    final double pillLeft = itemWidth * _selectedIndex + (itemWidth - _pillWidth) / 2;

    // Отступ снизу: системная навигация (кнопки/жесты Samsung, home indicator iOS)
    final double bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return Obx(() {
      final navController = Get.find<NavBarController>();
      final v = navController.visibility.value;
      final double scale = 0.85 + (0.15 * v);

      return AnimatedScale(
        scale: scale,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 8 + bottomInset),
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.center,
            children: [
              // Стеклянная подложка
              ClipRRect(
                borderRadius: BorderRadius.circular(30),
                child: BackdropFilter(
                  filter: ui.ImageFilter.blur(sigmaX: 40, sigmaY: 40),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 250),
                    height: _barHeight,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: isDark
                            ? [
                                Colors.black.withOpacity(0.78),
                                Colors.black.withOpacity(0.68),
                              ]
                            : [
                                Colors.white.withOpacity(0.94),
                                Colors.white.withOpacity(0.88),
                              ],
                      ),
                      borderRadius: BorderRadius.circular(30),
                      // светлая кромка, как у стекла
                      border: Border.all(
                        color: isDark
                            ? Colors.white.withOpacity(0.16)
                            : Colors.black.withOpacity(0.07),
                        width: 0.8,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(isDark ? 0.25 : 0.12),
                          blurRadius: 20,
                          spreadRadius: 0,
                          offset: const Offset(0, 8),
                        ),
                      ],
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),

              // Бегунок под активной иконкой
              AnimatedPositioned(
                duration: const Duration(milliseconds: 500),
                curve: Curves.easeOutCubic,
                left: pillLeft,
                top: 0,
                bottom: 0,
                child: Center(
                  child: AnimatedBuilder(
                    animation: _scaleAnimation,
                    builder: (context, child) {
                      final double animatedHeight = _pillHeight * _scaleAnimation.value;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        width: _pillWidth,
                        height: animatedHeight,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(animatedHeight / 2),
                          color: isDark
                              ? Colors.white.withOpacity(0.20)
                              : Colors.black.withOpacity(0.09),
                          border: Border.all(
                            color: isDark
                                ? Colors.white.withOpacity(0.12)
                                : Colors.black.withOpacity(0.05),
                            width: 1,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

              // Иконки: каждая в Expanded, чтобы бегунок точно попадал под них
              SizedBox(
                height: _barHeight,
                child: Row(
                  children: [
                    Expanded(
                      child: _NavItem(
                        index: 0,
                        currentIndex: _selectedIndex,
                        onTap: _onItemTapped,
                        icon: _NavIcons.homeOutline,
                        activeIcon: _NavIcons.homeFill,
                        isDark: isDark,
                        isRefreshing: _isRefreshingFeed,
                        iconSize: _iconSize,
                      ),
                    ),
                    Expanded(
                      child: _NavItem(
                        index: 1,
                        currentIndex: _selectedIndex,
                        onTap: _onItemTapped,
                        icon: _NavIcons.searchOutline,
                        activeIcon: _NavIcons.searchFill,
                        isDark: isDark,
                        iconSize: _iconSize,
                      ),
                    ),
                    Expanded(
                      child: _CenterButton(
                        index: 2,
                        onTap: _onItemTapped,
                        icon: _NavIcons.plus,
                        isDark: isDark,
                        circleSize: _plusCircle,
                        iconSize: _iconSize,
                      ),
                    ),
                    Expanded(
                      child: _NavItem(
                        index: 3,
                        currentIndex: _selectedIndex,
                        onTap: _onItemTapped,
                        icon: _NavIcons.chatOutline,
                        activeIcon: _NavIcons.chatFill,
                        isDark: isDark,
                        iconSize: _iconSize,
                      ),
                    ),
                    Expanded(
                      child: _NavItem(
                        index: 4,
                        currentIndex: _selectedIndex,
                        onTap: _onItemTapped,
                        icon: _NavIcons.userOutline,
                        activeIcon: _NavIcons.userFill,
                        isDark: isDark,
                        isRefreshing: _isRefreshingProfile,
                        iconSize: _iconSize,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}

// ============================================================
// 🎨 ИКОНКИ НИЖНЕЙ ПАНЕЛИ (Phosphor), только самописная панель
// Контур у обычной иконки, заливка у активной.
// true  = контур Bold (плотнее), false = Regular (тоньше)
// ============================================================
const bool _boldOutline = true;

class _NavIcons {
  static const IconData homeOutline =
      _boldOutline ? PhosphorIconsBold.house : PhosphorIconsRegular.house;
  static const IconData homeFill = PhosphorIconsFill.house;

  static const IconData searchOutline =
      _boldOutline ? PhosphorIconsBold.magnifyingGlass : PhosphorIconsRegular.magnifyingGlass;
  static const IconData searchFill = PhosphorIconsFill.magnifyingGlass;

  static const IconData plus =
      _boldOutline ? PhosphorIconsBold.plus : PhosphorIconsRegular.plus;

  static const IconData chatOutline =
      _boldOutline ? PhosphorIconsBold.chatCircle : PhosphorIconsRegular.chatCircle;
  static const IconData chatFill = PhosphorIconsFill.chatCircle;

  static const IconData userOutline =
      _boldOutline ? PhosphorIconsBold.user : PhosphorIconsRegular.user;
  static const IconData userFill = PhosphorIconsFill.user;
}

class _NavItem extends StatelessWidget {
  final int index;
  final int currentIndex;
  final void Function(int) onTap;
  final IconData icon;
  final IconData activeIcon;
  final bool isDark;
  final bool isRefreshing;
  final bool isCustomHome;
  final double iconSize;

  const _NavItem({
    super.key,
    required this.index,
    required this.currentIndex,
    required this.onTap,
    required this.icon,
    required this.activeIcon,
    required this.isDark,
    this.isRefreshing = false,
    this.isCustomHome = false,
    this.iconSize = 24,
  });

  @override
  Widget build(BuildContext context) {
    final bool isActive = index == currentIndex;

    // Активная: чёрная на светлых экранах, белая на тёмной ленте
    final Color activeColor = isDark ? Colors.white : Colors.black;
    // Все иконки одного цвета: чёрные на светлых экранах, белые на ленте.
    // Активную выделяет «таблетка» под ней.
    final Color iconColor = activeColor;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onTap(index),
      child: Center(
        child: isRefreshing
            ? CupertinoActivityIndicator(
                radius: iconSize * 0.43,
                color: activeColor,
              )
            : isCustomHome && index == 0
                ? HomeIcon(
                    isActive: isActive, // контур, а у активной заливка
                    color: iconColor,
                    size: iconSize,
                  )
                : Icon(
                    isActive ? activeIcon : icon,
                    size: iconSize,
                    color: iconColor,
                  ),
      ),
    );
  }
}

class _CenterButton extends StatelessWidget {
  final int index;
  final void Function(int) onTap;
  final IconData icon;
  final bool isDark;
  final double circleSize;
  final double iconSize;

  const _CenterButton({
    super.key,
    required this.index,
    required this.onTap,
    required this.icon,
    required this.isDark,
    this.circleSize = 40,
    this.iconSize = 24,
  });

  @override
  Widget build(BuildContext context) {
    // «+» открывает экран загрузки и сам никогда не «выбран»
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onTap(index),
      child: Center(
        child: Container(
          width: circleSize,
          height: circleSize,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.transparent,
          ),
          child: Icon(
            icon,
            size: iconSize,
              color: isDark ? Colors.white : Colors.black,
          ),
        ),
      ),
    );
  }
}

class HomeIcon extends StatelessWidget {
  final bool isActive;
  final Color color;
  final double size;

  const HomeIcon({
    super.key,
    required this.isActive,
    required this.color,
    this.size = 24,
  });

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size(size, size),
      painter: _HomePainter(isActive: isActive, color: color),
    );
  }
}

class _HomePainter extends CustomPainter {
  final bool isActive;
  final Color color;

  _HomePainter({required this.isActive, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..style = isActive ? PaintingStyle.fill : PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path();
    final w = size.width;
    final h = size.height;

    path.moveTo(w * 0.1, h * 0.4);
    path.quadraticBezierTo(w * 0.1, h * 0.35, w * 0.15, h * 0.35);
    path.lineTo(w * 0.4, h * 0.12);
    path.quadraticBezierTo(w * 0.5, h * 0.04, w * 0.6, h * 0.12);
    path.lineTo(w * 0.85, h * 0.35);
    path.quadraticBezierTo(w * 0.9, h * 0.35, w * 0.9, h * 0.4);
    path.lineTo(w * 0.85, h * 0.4);
    path.lineTo(w * 0.85, h * 0.8);
    path.quadraticBezierTo(w * 0.85, h * 0.88, w * 0.78, h * 0.88);
    path.lineTo(w * 0.22, h * 0.88);
    path.quadraticBezierTo(w * 0.15, h * 0.88, w * 0.15, h * 0.8);
    path.lineTo(w * 0.15, h * 0.4);
    path.lineTo(w * 0.1, h * 0.4);
    path.close();

    if (isActive) {
      final doorPath = Path();
      doorPath.moveTo(w * 0.38, h * 0.88);
      doorPath.lineTo(w * 0.38, h * 0.7);
      doorPath.lineTo(w * 0.62, h * 0.7);
      doorPath.lineTo(w * 0.62, h * 0.88);
      doorPath.close();

      final combinedPath = Path.combine(PathOperation.difference, path, doorPath);
      canvas.drawPath(combinedPath, paint);
    } else {
      canvas.drawPath(path, paint);

      final doorPaint = Paint()
        ..color = color
        ..strokeWidth = 2.0
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final doorPath = Path();
      doorPath.moveTo(w * 0.38, h * 0.7);
      doorPath.lineTo(w * 0.38, h * 0.88);
      doorPath.moveTo(w * 0.62, h * 0.7);
      doorPath.lineTo(w * 0.62, h * 0.88);
      doorPath.moveTo(w * 0.38, h * 0.7);
      doorPath.lineTo(w * 0.62, h * 0.7);

      canvas.drawPath(doorPath, doorPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _HomePainter oldDelegate) =>
      oldDelegate.isActive != isActive || oldDelegate.color != color;
}


// ============================================================
// 🌫️ ПЛАВНОЕ РАЗМЫТИЕ СНИЗУ (прогрессивный блюр)
// Несколько узких полос: у верхней сигма почти 0, у нижней — maxSigma.
// Сверху ложится мягкий тёмный градиент, он скрывает «ступеньки».
// Если на слабых телефонах лента начнёт терять кадры, уменьшите steps до 5
// или maxSigma до 6.
// ============================================================
class _ProgressiveBottomBlur extends StatelessWidget {
  final double height;
  final double maxSigma;
  final int steps;
  final double darkness; // насколько темнеет самый низ (0..1)

  const _ProgressiveBottomBlur({
    required this.height,
    this.maxSigma = 8,
    this.steps = 6,
    this.darkness = 0.25,
  });

  @override
  Widget build(BuildContext context) {
    final double bandHeight = height / steps;

    return IgnorePointer(
      child: SizedBox(
        height: height,
        child: Stack(
          children: [
            // Полосы размытия: сверху слабое, снизу сильное
            for (int i = 0; i < steps; i++)
              Positioned(
                top: i * bandHeight,
                left: 0,
                right: 0,
                // +1 px перекрытия, чтобы между полосами не было швов
                height: bandHeight + (i < steps - 1 ? 1 : 0),
                child: ClipRect(
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(
                      sigmaX: maxSigma * (i + 1) / steps,
                      sigmaY: maxSigma * (i + 1) / steps,
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),

            // Мягкое затемнение, нарастающее к низу
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withOpacity(0.0),
                      Colors.black.withOpacity(darkness),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}