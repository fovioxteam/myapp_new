// lib/widgets/post_item.dart

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../services/metrics_service.dart';
import '../controllers/post_controller.dart';
import '../screens/profile_screen.dart' as profile;
import '../screens/user_profile_screen.dart';
import '../widgets/comments_bottom_sheet.dart';
import '../services/follow_service.dart';
import '../screens/post_options_screen.dart';
import '../services/auth_service.dart';
import '../models/post_tag.dart';
import '../widgets/post_tags_overlay.dart';
import 'user_name_with_badge.dart';
import 'video_player_widget.dart';
import 'photo_layout.dart';
import 'swipe_to_close.dart';

import '../main.dart';

// ============================================================
// 🎨 ИКОНКИ ДЕЙСТВИЙ В ЛЕНТЕ (Phosphor)
// Контур у обычной иконки, заливка у активной (лайк, сохранение).
// true = контур Bold (плотнее), false = Regular (тоньше)
// Иконка тегов (звёздочки) остаётся прежней.
// ============================================================
const bool _feedBoldOutline = true;

class _FeedIcons {
  static const IconData heartOutline =
      _feedBoldOutline ? PhosphorIconsBold.heart : PhosphorIconsRegular.heart;
  static const IconData heartFill = PhosphorIconsFill.heart;

  static const IconData comment =
      _feedBoldOutline ? PhosphorIconsBold.chatCircle : PhosphorIconsRegular.chatCircle;

  static const IconData saveOutline =
      _feedBoldOutline ? PhosphorIconsBold.bookmarkSimple : PhosphorIconsRegular.bookmarkSimple;
  static const IconData saveFill = PhosphorIconsFill.bookmarkSimple;
}

mixin SafeActionMixin {
  final Map<String, bool> _actionInProgress = {};
  bool _canExecuteAction(String actionName) {
    if (_actionInProgress[actionName] == true) return false;
    _actionInProgress[actionName] = true;
    return true;
  }
  void _actionCompleted(String actionName) => _actionInProgress[actionName] = false;
  void disposeActions() => _actionInProgress.clear();
}

class PostItem extends StatefulWidget {
  final Map<String, dynamic> post;
  final bool isFullScreen;
  final bool keepAlive;
  final VoidCallback? onTap;
  final bool useMockData;
  final List<String>? followingUsers;
  final Map<String, bool>? likedPosts;
  final Map<String, bool>? savedPosts;
  final VoidCallback? onSwipeRightToNextTab;
  final VoidCallback? onSwipeLeftToPrevTab;
  final VoidCallback? onPostVisible;
  final VoidCallback? onPostHidden;
  final VoidCallback? onPostDeleted;
  final Function(String, bool)? onLikeChanged;
  final Function(String, bool)? onSaveChanged;
  final VoidCallback? onLinkClick;
  final int priority;
  final double? customBottomPadding;

  const PostItem({
    super.key,
    required this.post,
    this.isFullScreen = true,
    this.keepAlive = false,
    this.onTap,
    this.useMockData = false,
    this.followingUsers,
    this.likedPosts,
    this.savedPosts,
    this.onSwipeRightToNextTab,
    this.onSwipeLeftToPrevTab,
    this.onPostVisible,
    this.onPostHidden,
    this.onPostDeleted,
    this.onLikeChanged,
    this.onSaveChanged,
    this.onLinkClick,
    this.priority = 2,
    this.customBottomPadding,
  });

  @override
  State<PostItem> createState() => _PostItemState();
}

class _PostItemState extends State<PostItem>
    with TickerProviderStateMixin, AutomaticKeepAliveClientMixin, SafeActionMixin, RouteAware {

  @override
  bool get wantKeepAlive => widget.keepAlive;

  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAnalytics _analytics = FirebaseAnalytics.instance;
  final FollowService _followService = Get.find<FollowService>();
  final MetricsService _metrics = Get.find<MetricsService>();
  final PostController _postController = Get.find<PostController>();

  String get _postId => widget.post['id']?.toString() ?? '';

  late AnimationController _heartAnimationController;
  late AnimationController _likeIconController;
  late AnimationController _saveIconController;
  late AnimationController _followAnimationController;
  // открытие комментариев: им же двигается шторка и уменьшается пост
  late AnimationController _commentsController;
  // текущая высота шторки комментариев
  final ValueNotifier<double> _commentsHeight = ValueNotifier(0);

  late Animation<double> _likeIconScale;
  late Animation<double> _saveIconScale;

  bool _showHeartAnimation = false;
  // куда летит сердце (центр кнопки лайка)
  Offset? _heartTarget;
  final GlobalKey _likeButtonKey = GlobalKey();
  bool _isFollowing = false;
  bool _followButtonAnimating = false;
  bool _isToggling = false;

  Offset? _tapPosition;
  bool _hasImageError = false;
  int _currentCarouselIndex = 0;

  late PageController _carouselController;
  late List<String> _imageUrls = [];
  bool _isCarousel = false;

  final Map<String, String> _avatarCache = {};
  StreamSubscription<bool>? _followSubscription;
  bool _isExpanded = false;
  bool _didCallPostVisible = false;

  final Map<int, bool> _showTagsForCarouselIndex = {};

  static const String _fallbackImageUrl = 'https://via.placeholder.com/500?text=Image+error';
  static final Map<String, Widget> _previewWidgetCache = {};

  bool _isCurrentlyVisible = false;
  bool _isRouteVisible = true;

  String _cachedUserBadgeType = '';

  void _safeSetState(VoidCallback fn) {
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(fn);
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _initializeCarousel();
    _validateImageUrl();
    _loadFollowStatus();
    _initAnimations();

    _isRouteVisible = true;

    for (int i = 0; i < _imageUrls.length; i++) {
      _showTagsForCarouselIndex[i] = false;
    }

    _cachedUserBadgeType = widget.post['userBadgeType']?.toString() ?? '';

    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (int i = 0; i < _imageUrls.length; i++) {
        final url = _imageUrls[i];
        if (url.isNotEmpty && url != _fallbackImageUrl) {
          precacheImage(CachedNetworkImageProvider(url), context);
        }
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    try {
      MyApp.routeObserver.subscribe(this, ModalRoute.of(context) as PageRoute);
    } catch (e) {}
  }

  @override
  void dispose() {
    try { MyApp.routeObserver.unsubscribe(this); } catch (e) {}

    if (_didCallPostVisible && widget.onPostHidden != null) {
      widget.onPostHidden!.call();
    }
    // пролистнули, пока сердце летело: лайк всё равно ставим
    if (_showHeartAnimation && !_postController.isPostLiked(_postId)) {
      // после dispose, чтобы не обновлять экран во время его разборки
      final String id = _postId;
      final String ownerId = widget.post['userId']?.toString() ?? '';
      Future.microtask(() async {
        await _postController.toggleLike(id);
        await _sendLikeNotification(id, ownerId);
      });
    }
    disposeActions();
    _followSubscription?.cancel();
    _heartAnimationController.dispose();
    _likeIconController.dispose();
    _saveIconController.dispose();
    _followAnimationController.dispose();
    _commentsController.dispose();
    _commentsHeight.dispose();

    if (_isCarousel) _carouselController.dispose();
    _avatarCache.clear();
    super.dispose();
  }

  // ⚡ Порог 0.5 (два соседних поста не могут быть оба видны больше чем на 50%)
  // и обновление без лишней задержки в один кадр: видео стартует быстрее
  void _onVisibilityChanged(VisibilityInfo info) {
    final bool visible = info.visibleFraction >= 0.5 && _isRouteVisible;

    if (visible != _isCurrentlyVisible) {
      _isCurrentlyVisible = visible;

      if (mounted) setState(() {});

      if (visible) {
        if (widget.onPostVisible != null && !_didCallPostVisible) {
          widget.onPostVisible!.call();
          _didCallPostVisible = true;
        }
      } else {
        if (_didCallPostVisible && widget.onPostHidden != null) {
          widget.onPostHidden!.call();
          _didCallPostVisible = false;
        }
      }
    }
  }

  bool _isVideoPost() {
    final mediaType = widget.post['mediaType']?.toString() ?? '';
    if (mediaType == 'video') return true;
    final videoUrl = widget.post['videoUrl']?.toString() ?? '';
    if (videoUrl.isNotEmpty) return true;
    return false;
  }

  String? _getVideoUrl() {
    final videoUrl = widget.post['videoUrl']?.toString();
    if (videoUrl != null && videoUrl.isNotEmpty) return videoUrl;
    return null;
  }

  String? _getThumbnailUrl() => widget.post['thumbnailUrl']?.toString();

  BoxFit _getFitModeForIndex(int index) {
    final fitModes = widget.post['fitModes'] as List? ?? [];
    String mode = 'contain';
    if (index < fitModes.length) {
      mode = fitModes[index]?.toString() ?? 'contain';
    } else if (fitModes.isNotEmpty) {
      mode = fitModes.first?.toString() ?? 'contain';
    }
    return mode == 'cover' ? BoxFit.cover : BoxFit.contain;
  }

  // ============================================================
  // 🎬 Размер видео, который выбрал автор (хранится в fitModes строкой):
  //   'contain'               → Auto
  //   'cover'                 → Full
  //   'zoom:уровень:panX:panY' → промежуточный размер и/или сдвиг кадра
  // ============================================================
  _VideoLayout _getVideoLayout(int index) {
    final fitModes = widget.post['fitModes'] as List? ?? [];
    String mode = 'contain';
    if (index < fitModes.length) {
      mode = fitModes[index]?.toString() ?? 'contain';
    } else if (fitModes.isNotEmpty) {
      mode = fitModes.first?.toString() ?? 'contain';
    }

    if (mode == 'cover') return const _VideoLayout(1.0, 0.0, 0.0);

    if (mode.startsWith('zoom:')) {
      final parts = mode.split(':');
      if (parts.length == 4) {
        final level = double.tryParse(parts[1]);
        final px = double.tryParse(parts[2]);
        final py = double.tryParse(parts[3]);
        if (level != null && px != null && py != null) {
          return _VideoLayout(
            level.clamp(0.0, 1.0).toDouble(),
            px.clamp(-1.0, 1.0).toDouble(),
            py.clamp(-1.0, 1.0).toDouble(),
          );
        }
      }
    }

    return const _VideoLayout(0.0, 0.0, 0.0);
  }

  void _initAnimations() {
    _heartAnimationController = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));

    _likeIconController = AnimationController(vsync: this, duration: const Duration(milliseconds: 80));
    _likeIconScale = Tween<double>(begin: 1.0, end: 1.2).animate(CurvedAnimation(parent: _likeIconController, curve: Curves.easeOut));

    _saveIconController = AnimationController(vsync: this, duration: const Duration(milliseconds: 80));
    _saveIconScale = Tween<double>(begin: 1.0, end: 1.2).animate(CurvedAnimation(parent: _saveIconController, curve: Curves.easeOut));

    _followAnimationController = AnimationController(vsync: this, duration: const Duration(milliseconds: 200));

    _commentsController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 180),
    );
  }

  void _initializeCarousel() {
    _imageUrls = _getImageUrls();
    _isCarousel = _imageUrls.length > 1;
    for (int i = 0; i < _imageUrls.length; i++) {
      _showTagsForCarouselIndex[i] = false;
    }
    if (_isCarousel) _carouselController = PageController();
  }

  List<String> _getImageUrls() {
    final urls = <String>[];
    try {
      if (widget.post['imageUrls'] is List) {
        for (final item in widget.post['imageUrls'] as List<dynamic>) {
          if (item != null && item.toString().isNotEmpty && _isValidUrl(item.toString())) {
            urls.add(item.toString());
          }
        }
      }
      if (widget.post['images'] is List) {
        for (final item in widget.post['images'] as List<dynamic>) {
          if (item != null && item.toString().isNotEmpty && _isValidUrl(item.toString()) && !urls.contains(item.toString())) {
            urls.add(item.toString());
          }
        }
      }
      final mainUrl = widget.post['url']?.toString();
      if (mainUrl != null && mainUrl.isNotEmpty && _isValidUrl(mainUrl) && !urls.contains(mainUrl)) {
        urls.insert(0, mainUrl);
      }
      final imageUrl = widget.post['imageUrl']?.toString();
      if (imageUrl != null && imageUrl.isNotEmpty && _isValidUrl(imageUrl) && !urls.contains(imageUrl)) {
        urls.insert(0, imageUrl);
      }
      if (urls.isEmpty && _isVideoPost()) {
        final thumbnail = _getThumbnailUrl();
        if (thumbnail != null && thumbnail.isNotEmpty) urls.add(thumbnail);
      }
    } catch (e) {}
    if (urls.isEmpty) urls.add(_fallbackImageUrl);
    return urls;
  }

  bool _isValidUrl(String url) {
    if (url.isEmpty) return false;
    try {
      final uri = Uri.parse(url);
      return uri.isAbsolute && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty;
    } catch (e) { return false; }
  }

  void _validateImageUrl() {
    if (_imageUrls.isEmpty) {
      _safeSetState(() => _hasImageError = true);
      return;
    }
    bool hasValidUrl = false;
    for (final url in _imageUrls) {
      if (_isValidUrl(url)) { hasValidUrl = true; break; }
    }
    if (!hasValidUrl) _safeSetState(() => _hasImageError = true);
  }

  void _preloadMultipleImages() {
    for (int i = _currentCarouselIndex + 1; i <= _currentCarouselIndex + 3; i++) {
      if (i < _imageUrls.length) {
        final url = _imageUrls[i];
        if (url.isNotEmpty && url != _fallbackImageUrl) {
          precacheImage(CachedNetworkImageProvider(url), context);
        }
      }
    }
  }

  void _toggleTagsForCarouselIndex(int index) {
    setState(() {
      final current = _showTagsForCarouselIndex[index] ?? false;
      _showTagsForCarouselIndex[index] = !current;
    });
  }

  Future<void> _loadFollowStatus() async {
    final userId = widget.post['userId']?.toString();
    if (userId == null || userId.isEmpty) return;
    final currentUserId = _auth.currentUser?.uid;
    if (currentUserId == null || currentUserId == userId) {
      _safeSetState(() => _isFollowing = false);
      return;
    }
    try {
      final status = await _followService.checkFollowStatus(userId);
      if (!mounted) return;
      _safeSetState(() => _isFollowing = status);
      _followSubscription?.cancel();
      _followSubscription = _followService.getFollowStatusStream(userId).listen((newStatus) {
        if (_isToggling) return;
        if (!mounted) return;
        _safeSetState(() => _isFollowing = newStatus);
      }, onError: (error) {});
    } catch (e) {}
  }

  Future<void> _toggleFollow() async {
    if (!mounted || !_canExecuteAction('follow')) return;
    if (_isToggling) return;
    if (!AuthService.instance.isLoggedIn) {
      await AuthService.instance.requireAuth();
      _actionCompleted('follow');
      return;
    }
    final userId = widget.post['userId']?.toString() ?? '';
    final currentUser = _auth.currentUser;
    if (currentUser == null) {
      _actionCompleted('follow');
      return;
    }
    if (userId.isEmpty || userId == currentUser.uid) {
      _actionCompleted('follow');
      return;
    }
    _animateFollowButton();
    final previousStatus = _isFollowing;
    final newStatus = !previousStatus;
    _isToggling = true;
    if (mounted) setState(() => _isFollowing = newStatus);
    try {
      await _followService.toggleFollow(userId);
      await Future.delayed(const Duration(milliseconds: 800));
    } catch (e) {
      if (mounted) setState(() => _isFollowing = previousStatus);
    } finally {
      _isToggling = false;
      _actionCompleted('follow');
    }
  }

  void _animateFollowButton() {
    if (!mounted) return;
    _safeSetState(() => _followButtonAnimating = true);
    _followAnimationController.forward().then((_) {
      _safeSetState(() => _followButtonAnimating = false);
    });
  }

  void _navigateToProfile(String userId) {
    if (!mounted) return;
    final currentUser = _auth.currentUser;
    if (currentUser != null && userId == currentUser.uid) {
      Navigator.push(context, MaterialPageRoute(builder: (context) => const profile.ProfileScreen()));
    } else if (userId.isNotEmpty) {
      Navigator.push(context, MaterialPageRoute(builder: (context) => UserProfileScreen(userId: userId)));
    }
  }

  String _getUserAvatar(String? url) {
    if (url == null || url.isEmpty) return 'https://upload.wikimedia.org/wikipedia/commons/a/ac/Default_pfp.jpg';
    if (_avatarCache.containsKey(url)) return _avatarCache[url]!;
    if (_isValidUrl(url)) {
      _avatarCache[url] = url;
      return url;
    }
    return 'https://upload.wikimedia.org/wikipedia/commons/a/ac/Default_pfp.jpg';
  }

  Future<void> _toggleLike() async {
    if (!mounted || !_canExecuteAction('like')) return;
    if (!AuthService.instance.isLoggedIn) {
      final result = await AuthService.instance.requireAuth();
      if (result != true) { _actionCompleted('like'); return; }
    }
    final postId = widget.post['id']?.toString() ?? '';
    if (postId.isEmpty) { _actionCompleted('like'); return; }
    final wasLiked = _postController.isPostLiked(postId);
    HapticFeedback.lightImpact();
    _likeIconController.forward().then((_) => _likeIconController.reverse());
    await _postController.toggleLike(postId);
    if (!wasLiked) await _sendLikeNotification(postId, widget.post['userId']?.toString() ?? '');
    if (widget.onLikeChanged != null) {
      final isNowLiked = _postController.isPostLiked(postId);
      widget.onLikeChanged!(postId, isNowLiked);
    }
    _actionCompleted('like');
  }

  Future<void> _toggleSave() async {
    if (!mounted || !_canExecuteAction('save')) return;
    if (!AuthService.instance.isLoggedIn) {
      final result = await AuthService.instance.requireAuth();
      if (result != true) { _actionCompleted('save'); return; }
    }
    final postId = widget.post['id']?.toString() ?? '';
    if (postId.isEmpty) { _actionCompleted('save'); return; }
    HapticFeedback.lightImpact();
    _saveIconController.forward().then((_) => _saveIconController.reverse());
    await _postController.toggleSave(postId);
    if (widget.onSaveChanged != null) {
      final isNowSaved = _postController.isPostSaved(postId);
      widget.onSaveChanged!(postId, isNowSaved);
    }
    _actionCompleted('save');
  }

  Future<void> _sendLikeNotification(String postId, String postOwnerId) async {
    final currentUser = _auth.currentUser;
    if (currentUser == null) return;
    if (postOwnerId == currentUser.uid) return;
    try {
      final userDoc = await _firestore.collection('users').doc(currentUser.uid).get();
      final userData = userDoc.data() ?? {};
      await _firestore.collection('notifications').add({
        'userId': postOwnerId,
        'type': 'like',
        'senderId': currentUser.uid,
        'senderName': userData['username'] ?? currentUser.displayName ?? 'User',
        'senderAvatar': userData['avatarUrl'] ?? currentUser.photoURL ?? '',
        'postId': postId,
        'title': 'New Like',
        'body': 'liked your post',
        'isRead': false,
        'createdAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {}
  }

  void _showCommentsSheet() {
    if (!mounted) return;
    if (!AuthService.instance.isLoggedIn) {
      AuthService.instance.requireAuth();
      return;
    }
    final postId = widget.post['id']?.toString() ?? '';
    if (postId.isEmpty) return;
    _commentsHeight.value = MediaQuery.of(context).size.height * 0.6;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.transparent, // пост сверху не затемняем
      transitionAnimationController: _commentsController,
      builder: (context) => CommentsBottomSheet(
        onHeightChanged: (height) {
          if (mounted) _commentsHeight.value = height;
        },
        photoId: postId,
        postOwnerId: widget.post['userId']?.toString() ?? '',
        postImageUrl: _getCurrentImageUrl(),
      ),
    ).then((_) => _safeSetState(() {}));
  }

  // ============================================================
  // 💬 Как в TikTok: шторка комментариев выталкивает пост наверх,
  // и он уменьшается, чтобы целиком помещаться над ней
  // ============================================================
  Widget _pushedByComments(Widget media) {
    return LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: Listenable.merge([_commentsController, _commentsHeight]),
        child: media,
        builder: (itemContext, child) {
          // та же кривая, по которой Flutter выдвигает шторку
          final p = const Cubic(0.0, 0.0, 0.2, 1.0)
              .transform(_commentsController.value);
          var scale = 1.0;
          var top = 0.0;

          if (p > 0) {
            final screen = MediaQuery.of(this.context);
            final box = this.context.findRenderObject();
            final itemTop = box is RenderBox && box.attached && box.hasSize
                ? box.localToGlobal(Offset.zero).dy
                : 0.0;
            // свободное место между статус-баром и шторкой
            final free = screen.size.height -
                _commentsHeight.value -
                itemTop -
                screen.padding.top;
            final target = (free / constraints.maxHeight).clamp(0.0, 1.0);
            scale = 1 + (target - 1) * p;
            top = screen.padding.top * p;
          }

          // обёртки есть всегда, чтобы видео не пересоздавалось
          return Transform.translate(
            offset: Offset(0, top),
            child: Transform.scale(
              scale: scale,
              alignment: Alignment.topCenter,
              child: child,
            ),
          );
        },
      ),
    );
  }

  void _showPostOptions() {
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => PostOptionsScreen(
        post: widget.post,
        onPostDeleted: () {
          if (mounted) Get.back();
          if (widget.isFullScreen && mounted) Get.back();
          widget.onPostDeleted?.call();
        },
      ),
    );
  }

  // ============================================================
  // ✋ УДЕРЖАНИЕ: потянул = закрыть пост, отпустил на месте = меню
  // ============================================================
  SwipeToCloseState? get _closer =>
      context.findAncestorStateOfType<SwipeToCloseState>();

  void _onHoldStart(LongPressStartDetails details) {
    HapticFeedback.heavyImpact();
    final closer = _closer;
    if (closer == null) {
      _showPostOptions(); // в ленте всё как раньше
      return;
    }
    closer.start();
    setState(() => _showTagsForCarouselIndex.updateAll((_, __) => false));
  }

  void _onHoldMove(LongPressMoveUpdateDetails details) =>
      _closer?.update(details.offsetFromOrigin);

  void _onHoldEnd(LongPressEndDetails details) {
    if (_closer?.end(details.velocity) ?? false) _showPostOptions();
  }

  // прячет элемент, пока пост держат пальцем или открыты комментарии
  Widget _hideOnHold(Widget content) {
    final Widget child = FadeTransition(
      opacity: ReverseAnimation(_commentsController),
      child: content,
    );
    final closer = _closer;
    if (closer == null) return child;
    return ValueListenableBuilder<bool>(
      valueListenable: closer.held,
      child: child,
      builder: (context, held, child) => IgnorePointer(
        ignoring: held,
        child: AnimatedOpacity(
          opacity: held ? 0 : 1,
          duration: const Duration(milliseconds: 150),
          child: child,
        ),
      ),
    );
  }

  void _handleDoubleTap() {
    if (!mounted) return;
    if (_postId.isEmpty || _showHeartAnimation) return;
    if (_postController.isPostLiked(_postId)) return;

    // гость: сразу просим войти, без анимации
    if (!AuthService.instance.isLoggedIn) {
      _toggleLike();
      return;
    }

    HapticFeedback.lightImpact();
    _startLikeAnimation();
  }

  // Сердце появляется под пальцем, летит к кнопке лайка,
  // и только после этого лайк загорается
  void _startLikeAnimation() {
    if (!mounted || _tapPosition == null) {
      _toggleLike();
      return;
    }

    final itemBox = context.findRenderObject() as RenderBox?;
    final likeBox = _likeButtonKey.currentContext?.findRenderObject() as RenderBox?;
    if (itemBox == null || likeBox == null) {
      _toggleLike();
      return;
    }

    setState(() {
      _heartTarget = itemBox.globalToLocal(
        likeBox.localToGlobal(likeBox.size.center(Offset.zero)),
      );
      _showHeartAnimation = true;
    });

    _heartAnimationController.forward(from: 0.0).then((_) {
      if (!mounted) return;
      setState(() => _showHeartAnimation = false);
      // пока летело, могли нажать на кнопку: тогда не снимаем лайк
      if (!_postController.isPostLiked(_postId)) _toggleLike();
    });
  }

  Widget _buildFlyingHeart() {
    const double size = 100; // размер сердца при появлении
    const double endScale = 36 / size; // = размер иконки лайка

    return Positioned(
      left: 0,
      top: 0,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _heartAnimationController,
          builder: (context, child) {
            final double t = _heartAnimationController.value;
            final Offset start = _tapPosition!;
            final Offset end = _heartTarget!;

            Offset position = start;
            double scale;

            if (t < 0.25) {
              // появление
              scale = 1.15 * Curves.easeOut.transform(t / 0.25);
            } else if (t < 0.35) {
              // лёгкая "посадка"
              scale = 1.15 - 0.15 * Curves.easeInOut.transform((t - 0.25) / 0.10);
            } else if (t < 0.50) {
              // пауза
              scale = 1.0;
            } else {
              // полёт по дуге к кнопке с уменьшением
              final double p = Curves.easeInOutCubic.transform((t - 0.50) / 0.50);
              final Offset control = Offset((start.dx + end.dx) / 2, math.min(start.dy, end.dy) - 60);
              final double q = 1 - p;
              position = start * (q * q) + control * (2 * q * p) + end * (p * p);
              scale = 1.0 + (endScale - 1.0) * p;
            }

            return Transform.translate(
              offset: position - const Offset(size / 2, size / 2),
              child: Transform.scale(scale: scale, child: child),
            );
          },
          child: const Icon(_FeedIcons.heartFill, color: Color(0xFFFF2D55), size: size),
        ),
      ),
    );
  }

  String _getTimeAgo(DateTime date) {
    final now = DateTime.now();
    final difference = now.difference(date);
    if (difference.inSeconds < 60) return 'now';
    if (difference.inMinutes < 60) return '${difference.inMinutes}m';
    if (difference.inHours < 24) return '${difference.inHours}h';
    if (difference.inDays < 7) return '${difference.inDays}d';
    if (difference.inDays < 30) return '${(difference.inDays / 7).floor()}w';
    if (difference.inDays < 365) return '${(difference.inDays / 30).floor()}mo';
    return '${(difference.inDays / 365).floor()}y';
  }

  String _formatNumber(int number) {
    if (number >= 1000000) return '${(number / 1000000).toStringAsFixed(1)}M';
    if (number >= 1000) return '${(number / 1000).toStringAsFixed(1)}K';
    return number.toString();
  }

  String _getCurrentImageUrl() {
    if (_imageUrls.isEmpty) return _fallbackImageUrl;
    if (_currentCarouselIndex < _imageUrls.length) {
      final url = _imageUrls[_currentCarouselIndex];
      return _isValidUrl(url) ? url : _fallbackImageUrl;
    }
    return _fallbackImageUrl;
  }

  List<PostTag> _getTagsFromPost(Map<String, dynamic> post) {
    final tagsData = post['tags'] as List? ?? [];
    return tagsData.map((e) => PostTag.fromJson(e as Map<String, dynamic>)).toList();
  }

  Widget _buildVideoPlayerContent() {
    final videoUrl = _getVideoUrl();
    if (videoUrl == null || videoUrl.isEmpty) {
      return Container(color: Colors.black, child: const Center(child: Text('Video unavailable', style: TextStyle(color: Colors.white70))));
    }
    final layout = _getVideoLayout(_currentCarouselIndex);
    Widget player(bool held) => VideoPlayerWidget(
          videoUrl: videoUrl,
          showControls: !held,
          isVisible: _isCurrentlyVisible,
          thumbnailUrl: _getThumbnailUrl(),
          fit: _getFitModeForIndex(_currentCarouselIndex),
          sizeLevel: layout.level,
          panX: layout.panX,
          panY: layout.panY,
        );

    final closer = _closer;
    if (closer == null) return player(false);
    return ValueListenableBuilder<bool>(
      valueListenable: closer.held,
      builder: (context, held, _) => player(held),
    );
  }

  Widget _buildTagsOverlay() {
    final allTags = _getTagsFromPost(widget.post);
    final tagsForThisImage = allTags.where((tag) => tag.id.contains('_$_currentCarouselIndex')).toList();
    if (tagsForThisImage.isEmpty) return const SizedBox.shrink();
    return Positioned.fill(
      child: PostTagsOverlay(
        tags: tagsForThisImage,
        isVisible: _showTagsForCarouselIndex[_currentCarouselIndex] ?? false,
        onTagTap: (tag) async {
          widget.onLinkClick?.call();
          final url = Uri.parse(tag.url);
          if (await canLaunchUrl(url)) await launchUrl(url, mode: LaunchMode.externalApplication);
        },
        onTagMoved: (tag, newX, newY) {},
      ),
    );
  }

  Widget _buildFullScreenVideoPost() {
    final hasCaption = widget.post['caption'] != null && widget.post['caption'].toString().isNotEmpty;
    final double bottomPadding = MediaQuery.of(context).padding.bottom + (54 + 16 + 16) - 85;

    return GestureDetector(
      onLongPressStart: _onHoldStart,
      onLongPressMoveUpdate: _onHoldMove,
      onLongPressEnd: _onHoldEnd,
      onDoubleTapDown: (details) {
        final box = context.findRenderObject() as RenderBox?;
        if (box != null) {
          _tapPosition = box.globalToLocal(details.globalPosition);
        }
      },
      onDoubleTap: _handleDoubleTap,
      behavior: HitTestBehavior.translucent,
      child: Container(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _pushedByComments(Stack(
              fit: StackFit.expand,
              children: [
                _buildVideoPlayerContent(),
                _buildTagsOverlay(),
              ],
            )),
            _hideOnHold(Padding(
              padding: EdgeInsets.only(left: 16, right: 16, bottom: bottomPadding),
              child: Stack(
                children: [
                  Positioned(bottom: hasCaption ? 2 : 5, left: 0, right: 60, child: _buildUserInfoAndCaption()),
                  Positioned(bottom: (hasCaption ? 2 : 5) + (widget.customBottomPadding ?? 0), right: 0, child: _buildActionButtons()),
                ],
              ),
            )),
            if (_showHeartAnimation) _buildFlyingHeart(),
          ],
        ),
      ),
    );
  }

  Widget _buildFullScreenPost() {
    final imageUrl = _getCurrentImageUrl();
    final hasCaption = widget.post['caption'] != null && widget.post['caption'].toString().isNotEmpty;
    final bool isFullScreenMode = _getFitModeForIndex(_currentCarouselIndex) == BoxFit.cover;
    final double bottomPadding = MediaQuery.of(context).padding.bottom + (54 + 16 + 16) - 85;

    return GestureDetector(
      onLongPressStart: _onHoldStart,
      onLongPressMoveUpdate: _onHoldMove,
      onLongPressEnd: _onHoldEnd,
      onDoubleTapDown: (details) {
        final box = context.findRenderObject() as RenderBox?;
        if (box != null) _tapPosition = box.globalToLocal(details.globalPosition);
      },
      onDoubleTap: _handleDoubleTap,
      onTap: () {
        final allTags = _getTagsFromPost(widget.post);
        if (allTags.where((tag) => tag.id.contains('_$_currentCarouselIndex')).isNotEmpty) {
          _toggleTagsForCarouselIndex(_currentCarouselIndex);
        }
      },
      behavior: HitTestBehavior.opaque,
      child: Container(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _pushedByComments(
              _isCarousel && _imageUrls.length > 1
                  ? _buildCarousel()
                  : _isCustomSize(_currentCarouselIndex) && !_hasImageError
                      ? _buildSizedImage(imageUrl, _currentCarouselIndex)
                      : isFullScreenMode
                          ? _buildFullImage(imageUrl)
                          : _buildAutoImage(imageUrl),
            ),
            Positioned(
              bottom: 0, left: 0, right: 0,
              child: _hideOnHold(IgnorePointer(
                ignoring: true,
                child: Container(
                  height: 80,
                  decoration: BoxDecoration(gradient: LinearGradient(begin: Alignment.bottomCenter, end: Alignment.topCenter, colors: [Colors.black.withOpacity(0.2), Colors.transparent])),
                ),
              )),
            ),
            if (_isCarousel && _imageUrls.length > 1)
              Positioned(
                bottom: bottomPadding + 10, left: 0, right: 0,
                child: _hideOnHold(IgnorePointer(ignoring: true, child: _buildTikTokIndicators())),
              ),
            _hideOnHold(Padding(
              padding: EdgeInsets.only(left: 16, right: 16, bottom: bottomPadding),
              child: Stack(
                children: [
                  Positioned(bottom: hasCaption ? 2 : 5, left: 0, right: 60, child: _buildUserInfoAndCaption()),
                  Positioned(bottom: (hasCaption ? 2 : 5) + (widget.customBottomPadding ?? 0), right: 0, child: _buildActionButtons()),
                ],
              ),
            )),
            if (_showHeartAnimation) _buildFlyingHeart(),
          ],
        ),
      ),
    );
  }

  Widget _buildAutoImage(String imageUrl) {
    final allTags = _getTagsFromPost(widget.post);
    final tagsForThisImage = allTags.where((tag) => tag.id.contains('_$_currentCarouselIndex')).toList();
    return Center(
      child: AspectRatio(
        aspectRatio: 9 / 16,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _hasImageError ? _buildErrorWidget() : CachedNetworkImage(
              imageUrl: imageUrl,
              fit: BoxFit.contain,
              width: double.infinity,
              height: double.infinity,
              fadeInDuration: Duration.zero,
              fadeOutDuration: Duration.zero,
              placeholder: (context, url) => Container(color: Colors.black),
              errorWidget: (context, url, error) => Container(color: Colors.black, child: const Icon(Icons.broken_image, color: Colors.white)),
            ),
            if (tagsForThisImage.isNotEmpty)
              PostTagsOverlay(
                tags: tagsForThisImage,
                isVisible: _showTagsForCarouselIndex[_currentCarouselIndex] ?? false,
                onTagTap: (tag) async {
                  widget.onLinkClick?.call();
                  final url = Uri.parse(tag.url);
                  if (await canLaunchUrl(url)) await launchUrl(url, mode: LaunchMode.externalApplication);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFullImage(String imageUrl) {
    final allTags = _getTagsFromPost(widget.post);
    final tagsForThisImage = allTags.where((tag) => tag.id.contains('_$_currentCarouselIndex')).toList();
    return Stack(
      fit: StackFit.expand,
      children: [
        _hasImageError ? _buildErrorWidget() : CachedNetworkImage(
          imageUrl: imageUrl,
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          fadeInDuration: Duration.zero,
          fadeOutDuration: Duration.zero,
          placeholder: (context, url) => Container(color: Colors.black),
          errorWidget: (context, url, error) => Container(color: Colors.black, child: const Icon(Icons.broken_image, color: Colors.white)),
        ),
        if (tagsForThisImage.isNotEmpty)
          PostTagsOverlay(
            tags: tagsForThisImage,
            isVisible: _showTagsForCarouselIndex[_currentCarouselIndex] ?? false,
            onTagTap: (tag) async {
              widget.onLinkClick?.call();
              final url = Uri.parse(tag.url);
              if (await canLaunchUrl(url)) await launchUrl(url, mode: LaunchMode.externalApplication);
            },
          ),
      ],
    );
  }

  // автор выбрал промежуточный размер или сдвинул кадр
  bool _isCustomSize(int index) => _photoCode(index).startsWith('zoom:');

  String _photoCode(int index) {
    final fitModes = widget.post['fitModes'] as List? ?? [];
    if (index < fitModes.length) return fitModes[index]?.toString() ?? 'contain';
    if (fitModes.isNotEmpty) return fitModes.first?.toString() ?? 'contain';
    return 'contain';
  }

  Widget _buildSizedImage(String imageUrl, int index) {
    final tags = _getTagsFromPost(widget.post)
        .where((tag) => tag.id.contains('_$index'))
        .toList();
    return PhotoFrame(
      key: ValueKey('sized_$imageUrl'),
      image: CachedNetworkImageProvider(imageUrl),
      layout: PhotoLayout.parse(_photoCode(index)),
      overlay: tags.isEmpty
          ? null
          : PostTagsOverlay(
              tags: tags,
              isVisible: _showTagsForCarouselIndex[index] ?? false,
              onTagTap: (tag) async {
                widget.onLinkClick?.call();
                final url = Uri.parse(tag.url);
                if (await canLaunchUrl(url)) await launchUrl(url, mode: LaunchMode.externalApplication);
              },
            ),
    );
  }

  Widget _buildCarousel() {
    final fitModes = widget.post['fitModes'] as List? ?? [];
    return PageView.builder(
      controller: _carouselController,
      scrollDirection: Axis.horizontal,
      physics: const BouncingScrollPhysics(),
      itemCount: _imageUrls.length,
      allowImplicitScrolling: true,
      onPageChanged: (index) {
        if (!mounted) return;
        _safeSetState(() {
          _currentCarouselIndex = index;
          for (int i = 0; i < _imageUrls.length; i++) _showTagsForCarouselIndex[i] = false;
        });
        _preloadMultipleImages();
      },
      itemBuilder: (context, index) {
        final url = _imageUrls[index];
        String mode = 'contain';
        if (index < fitModes.length) mode = fitModes[index]?.toString() ?? 'contain';
        else if (fitModes.isNotEmpty) mode = fitModes.first?.toString() ?? 'contain';
        return RepaintBoundary(
          key: ValueKey('carousel_page_$index'),
          child: mode.startsWith('zoom:')
              ? _buildSizedImage(url, index)
              : mode == 'cover'
                  ? _buildFullCarouselItem(url, index)
                  : _buildAutoCarouselItem(url, index),
        );
      },
    );
  }

  Widget _buildAutoCarouselItem(String url, int index) {
    final allTags = _getTagsFromPost(widget.post);
    final tagsForThisImage = allTags.where((tag) => tag.id.contains('_$index')).toList();
    return Center(
      child: AspectRatio(
        aspectRatio: 9 / 16,
        child: Stack(
          fit: StackFit.expand,
          children: [
            CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.contain,
              fadeInDuration: Duration.zero,
              fadeOutDuration: Duration.zero,
              placeholder: (context, url) => Container(color: Colors.black),
              errorWidget: (context, url, error) => Container(color: Colors.black, child: const Icon(Icons.broken_image, color: Colors.white)),
            ),
            if (tagsForThisImage.isNotEmpty)
              PostTagsOverlay(
                tags: tagsForThisImage,
                isVisible: _showTagsForCarouselIndex[index] ?? false,
                onTagTap: (tag) async {
                  widget.onLinkClick?.call();
                  final url = Uri.parse(tag.url);
                  if (await canLaunchUrl(url)) await launchUrl(url, mode: LaunchMode.externalApplication);
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFullCarouselItem(String url, int index) {
    final allTags = _getTagsFromPost(widget.post);
    final tagsForThisImage = allTags.where((tag) => tag.id.contains('_$index')).toList();
    return Center(
      child: Stack(
        fit: StackFit.expand,
        children: [
          CachedNetworkImage(
            imageUrl: url,
            fit: BoxFit.cover,
            fadeInDuration: Duration.zero,
            fadeOutDuration: Duration.zero,
            placeholder: (context, url) => Container(color: Colors.black),
            errorWidget: (context, url, error) => Container(color: Colors.black, child: const Icon(Icons.broken_image, color: Colors.white)),
          ),
          if (tagsForThisImage.isNotEmpty)
            PostTagsOverlay(
              tags: tagsForThisImage,
              isVisible: _showTagsForCarouselIndex[index] ?? false,
              onTagTap: (tag) async {
                widget.onLinkClick?.call();
                final url = Uri.parse(tag.url);
                if (await canLaunchUrl(url)) await launchUrl(url, mode: LaunchMode.externalApplication);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildTikTokIndicators() {
    final totalImages = _imageUrls.length;
    final currentIndex = _currentCarouselIndex;
    if (totalImages <= 3) {
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: List.generate(totalImages, (index) => AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
          width: index == currentIndex ? 8 : 6,
          height: index == currentIndex ? 8 : 6,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(shape: BoxShape.circle, color: index == currentIndex ? Colors.white : Colors.white.withOpacity(0.4)),
        )),
      );
    }
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _buildIndicator(index: 0, isCurrent: currentIndex == 0),
        _buildIndicator(index: 1, isCurrent: currentIndex > 0 && currentIndex < totalImages - 1),
        _buildIndicator(index: 2, isCurrent: currentIndex == totalImages - 1),
      ],
    );
  }

  Widget _buildIndicator({required int index, required bool isCurrent}) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
      width: isCurrent ? 10 : 6,
      height: isCurrent ? 10 : 6,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(shape: BoxShape.circle, color: isCurrent ? Colors.white : Colors.white.withOpacity(0.4)),
    );
  }

  // ============================================================
  // 🔥 USER INFO + БЫСТРАЯ АВАТАРКА (CachedNetworkImage + ClipOval)
  // ============================================================
  Widget _buildUserInfoAndCaption() {
    final postId = widget.post['id']?.toString() ?? '';

    return Obx(() {
      final freshPost = _postController.posts[postId] ?? widget.post;

      final userName = freshPost['userName'] ?? widget.post['userName'] ?? 'Anonymous';

      // 🔥 Аватарка: всегда берем САМУЮ СВЕЖУЮ из freshPost (после updateAvatarInCache)
      final userAvatar = freshPost['userAvatar']?.toString()
          ?? widget.post['userAvatar']?.toString()
          ?? '';

      final userId = freshPost['userId'] ?? widget.post['userId'];
      final caption = freshPost['caption'] ?? widget.post['caption'] ?? '';
      final createdAt = freshPost['createdAt'] ?? widget.post['createdAt'];

      // 🔥 Галочка с кэшем
      final rawBadgeType = freshPost['userBadgeType']?.toString()
          ?? widget.post['userBadgeType']?.toString()
          ?? '';
      if (rawBadgeType.isNotEmpty) _cachedUserBadgeType = rawBadgeType;
      final hasBadge = _cachedUserBadgeType.isNotEmpty || rawBadgeType.isNotEmpty;

      final cachedAvatar = _getUserAvatar(userAvatar);

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              GestureDetector(
                onTap: () => _navigateToProfile(userId?.toString() ?? ''),
                child: Container(
                  width: 32,
                  height: 32,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 6)],
                  ),
                  child: ClipOval(
                    child: CachedNetworkImage(
                      imageUrl: cachedAvatar,
                      width: 32,
                      height: 32,
                      fit: BoxFit.cover,
                      // ⚡ Только ширина: если задать и ширину, и высоту,
                      // Flutter сжимает фото в квадрат и аватарка выглядит приплюснутой
                      memCacheWidth: 128,
                      fadeInDuration: Duration.zero,
                      fadeOutDuration: Duration.zero,
                      placeholder: (_, __) => Container(width: 32, height: 32, color: Colors.grey[800]),
                      errorWidget: (_, __, ___) => Container(
                        width: 32,
                        height: 32,
                        color: Colors.grey[800],
                        child: const Icon(Icons.person, size: 20, color: Colors.white54),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Flexible(
                      child: GestureDetector(
                        onTap: () => _navigateToProfile(userId?.toString() ?? ''),
                        child: UserNameWithBadge(
                          name: userName,
                          badgeType: null,
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold, shadows: [Shadow(color: Colors.black38, blurRadius: 6)]),
                          iconSize: 10,
                          customBadge: hasBadge ? const _FeedWhiteBadge() : null,
                        ),
                      ),
                    ),
                    if (userId != null && userId != _auth.currentUser?.uid)
                      Container(
                        margin: const EdgeInsets.only(left: 8),
                        width: 76,
                        height: 26,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _toggleFollow,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 200),
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0),
                            decoration: BoxDecoration(
                              color: _isFollowing ? Colors.white.withOpacity(0.2) : Colors.transparent,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: _isFollowing ? Colors.white.withOpacity(0.3) : Colors.white.withOpacity(0.5), width: 1),
                            ),
                            child: Center(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  _isFollowing ? "Following" : "Follow",
                                  style: TextStyle(color: _isFollowing ? Colors.white : Colors.white.withOpacity(0.9), fontSize: 12, fontWeight: FontWeight.w600),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (caption.isNotEmpty) ...[
            const SizedBox(height: 12),
            GestureDetector(
              onTap: () => _safeSetState(() => _isExpanded = !_isExpanded),
              child: AnimatedSize(
                duration: const Duration(milliseconds: 400),
                curve: Curves.easeOutCubic,
                child: Container(
                  width: MediaQuery.of(context).size.width * 0.7,
                  constraints: BoxConstraints(maxHeight: _isExpanded ? 200 : 40),
                  child: SingleChildScrollView(
                    physics: _isExpanded ? const AlwaysScrollableScrollPhysics() : const NeverScrollableScrollPhysics(),
                    child: Text(caption, style: const TextStyle(color: Colors.white, fontSize: 14, shadows: [Shadow(color: Colors.black38, blurRadius: 6)])),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          if (createdAt != null)
            Builder(
              builder: (context) {
                DateTime postTime;
                try {
                  postTime = (createdAt is Timestamp) ? (createdAt as Timestamp).toDate() : (createdAt as DateTime?) ?? DateTime.now();
                  return Text(_getTimeAgo(postTime), style: const TextStyle(color: Colors.white70, fontSize: 12, shadows: [Shadow(color: Colors.black38, blurRadius: 4)]));
                } catch (e) {
                  return const SizedBox.shrink();
                }
              },
            ),
        ],
      );
    });
  }

  Widget _buildActionButton({
    required VoidCallback onTap,
    required IconData icon,
    required int count,
    Animation<double>? scaleAnimation,
    double iconSize = 34,
    Key? iconKey,
  }) {
    Widget button = GestureDetector(
      onTap: () {
        HapticFeedback.mediumImpact();
        onTap();
      },
      child: SizedBox(
        key: iconKey,
        width: 42,
        child: Icon(icon, color: Colors.white, size: iconSize, shadows: const [Shadow(color: Colors.black38, blurRadius: 6)]),
      ),
    );
    if (scaleAnimation != null) button = ScaleTransition(scale: scaleAnimation, child: button);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        button,
        const SizedBox(height: 2),
        Text(_formatNumber(count), style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700, shadows: [Shadow(color: Colors.black45, blurRadius: 5)])),
      ],
    );
  }

  Widget _buildActionButtons() {
    final postId = widget.post['id']?.toString() ?? '';
    return Obx(() {
      final freshPost = _postController.posts[postId] ?? widget.post;
      final isLiked = _postController.isPostLiked(postId);
      final isSaved = _postController.isPostSaved(postId);
      final allTags = _getTagsFromPost(freshPost);
      final hasTagsForThisImage = allTags.where((tag) => tag.id.contains('_$_currentCarouselIndex')).isNotEmpty;

      return SizedBox(
        width: 52,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            _buildActionButton(iconKey: _likeButtonKey, onTap: _toggleLike, icon: isLiked ? _FeedIcons.heartFill : _FeedIcons.heartOutline, count: (freshPost['likes'] ?? 0) as int, scaleAnimation: _likeIconScale, iconSize: 36),
            const SizedBox(height: 18),
            _buildActionButton(onTap: _showCommentsSheet, icon: _FeedIcons.comment, count: (freshPost['comments'] ?? 0) as int, iconSize: 32),
            const SizedBox(height: 18),
            _buildActionButton(onTap: _toggleSave, icon: isSaved ? _FeedIcons.saveFill : _FeedIcons.saveOutline, count: (freshPost['saves'] ?? 0) as int, scaleAnimation: _saveIconScale, iconSize: 32),
            if (hasTagsForThisImage) ...[
              const SizedBox(height: 18),
              RepaintBoundary(
                child: GestureDetector(
                  onTap: () {
                    HapticFeedback.mediumImpact();
                    _toggleTagsForCarouselIndex(_currentCarouselIndex);
                  },
                  child: const SizedBox(width: 42, child: Icon(Icons.auto_awesome, color: Colors.white, size: 32)),
                ),
              ),
            ],
          ],
        ),
      );
    });
  }

  Widget _buildErrorWidget() {
    return Container(
      color: Colors.grey[900],
      child: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.broken_image, color: Colors.grey[600], size: 60),
            const SizedBox(height: 16),
            const Text("Image not available", style: TextStyle(color: Colors.grey, fontSize: 16)),
            const SizedBox(height: 8),
            ElevatedButton(
              onPressed: () {
                if (!mounted) return;
                _safeSetState(() => _hasImageError = false);
              },
              child: const Text("Retry"),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreviewPost() {
    final postId = widget.post['id']?.toString() ?? '';
    final imageUrl = _getCurrentImageUrl();
    if (_isVideoPost()) return _buildVideoPreview();

    final cacheKey = 'photo_$postId';
    if (_previewWidgetCache.containsKey(cacheKey)) return _previewWidgetCache[cacheKey]!;

    final cachedWidget = RepaintBoundary(
      key: ValueKey('preview_${postId}_fixed'),
      child: GestureDetector(
        onLongPress: () {
          HapticFeedback.heavyImpact();
          _showPostOptions();
        },
        onTap: widget.onTap,
        child: Container(
          color: Colors.grey[100],
          child: Stack(
            fit: StackFit.expand,
            children: [
              _hasImageError
                  ? _buildErrorWidget()
                  : CachedNetworkImage(
                      imageUrl: imageUrl,
                      fit: BoxFit.cover,
                      fadeInDuration: Duration.zero,
                      fadeOutDuration: Duration.zero,
                      // ⚡ Только ширина, чтобы превью не искажалось
                      memCacheWidth: 400,
                      placeholder: (context, url) => Container(color: Colors.grey[300]),
                      errorWidget: (context, url, error) => Container(color: Colors.grey[300], child: const Icon(Icons.broken_image, color: Colors.grey)),
                    ),
            ],
          ),
        ),
      ),
    );
    _previewWidgetCache[cacheKey] = cachedWidget;
    return cachedWidget;
  }

  Widget _buildVideoPreview() {
    final imageUrl = _getCurrentImageUrl();
    return GestureDetector(
      onTap: widget.onTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CachedNetworkImage(
            imageUrl: imageUrl,
            fit: BoxFit.cover,
            placeholder: (context, url) => Container(color: Colors.grey[900]),
            errorWidget: (context, url, error) => Container(color: Colors.grey[900], child: const Icon(Icons.broken_image, color: Colors.grey)),
          ),
          const Center(child: Icon(Icons.play_circle_outline, color: Colors.white, size: 60)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_isVideoPost()) {
      return RepaintBoundary(
        child: VisibilityDetector(
          key: ValueKey('video_${widget.post['id']}'),
          onVisibilityChanged: _onVisibilityChanged,
          child: widget.isFullScreen ? _buildFullScreenVideoPost() : _buildPreviewPost(),
        ),
      );
    }
    return widget.isFullScreen ? _buildFullScreenPost() : _buildPreviewPost();
  }
}

// ============================================================
// 🔥 ГАЛОЧКА
// ============================================================
class _FeedWhiteBadge extends StatelessWidget {
  const _FeedWhiteBadge();
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 14, height: 14,
      child: CustomPaint(painter: _FeedWhiteBadgePainter()),
    );
  }
}

class _FeedWhiteBadgePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width; final h = size.height; final center = Offset(w / 2, h / 2);
    canvas.saveLayer(Offset.zero & size, Paint());
    final badgePaint = Paint()..color = Colors.white..style = PaintingStyle.fill..isAntiAlias = true;
    final path = Path();
    const int lobes = 8; const int steps = 160;
    final double baseRadius = w * 0.435; final double waveAmplitude = w * 0.055;
    for (int i = 0; i <= steps; i++) {
      final double theta = (i / steps) * 2 * math.pi;
      final double r = baseRadius + waveAmplitude * math.cos(lobes * theta);
      final double x = center.dx + r * math.cos(theta); final double y = center.dy + r * math.sin(theta);
      if (i == 0) path.moveTo(x, y); else path.lineTo(x, y);
    }
    path.close(); canvas.drawPath(path, badgePaint);
    final checkPaint = Paint()
      ..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = w * 0.12
      ..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round..blendMode = BlendMode.clear..isAntiAlias = true;
    final checkPath = Path()..moveTo(w * 0.31, h * 0.51)..lineTo(w * 0.44, h * 0.64)..lineTo(w * 0.70, h * 0.37);
    canvas.drawPath(checkPath, checkPaint); canvas.restore();
  }
  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _VideoLayout {
  final double level;
  final double panX;
  final double panY;
  const _VideoLayout(this.level, this.panX, this.panY);
}