// lib/screens/post_preview_screen.dart

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:image_picker/image_picker.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:video_player/video_player.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/media_types.dart';
import 'post_caption_screen.dart';
import '../controllers/post_controller.dart';
import '../models/post_tag.dart';
import '../widgets/tag_editor_widget.dart';
import '../widgets/post_tags_overlay.dart';
import 'webview_screen.dart';

const int maxTagsPerPost = 10;

class PostPreviewScreen extends StatefulWidget {
  final List<File> selectedFiles;
  final List<AssetEntity>? selectedAssets;
  final File? cameraImage;
  final MediaUploadType mediaType;

  const PostPreviewScreen({
    super.key,
    required this.selectedFiles,
    this.selectedAssets,
    this.cameraImage,
    this.mediaType = MediaUploadType.image,
  });

  @override
  State<PostPreviewScreen> createState() => _PostPreviewScreenState();
}

class _PostPreviewScreenState extends State<PostPreviewScreen>
    with SingleTickerProviderStateMixin {
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final PostController _postController = Get.find<PostController>();

  late PageController _pageController;
  int _currentIndex = 0;

  bool _isZoomed = false;
  final TransformationController _transformationController = TransformationController();
  final Map<int, BoxFit> _fitModeForIndex = {};
  final Map<int, Matrix4> _transformations = {};

  final List<PostTag> _tags = [];
  double? _tapX;
  double? _tapY;

  Timer? _moveTimer;
  bool _isMoving = false;

  VideoPlayerController? _videoController;
  bool _isVideoInitialized = false;
  bool _isVideoPlaying = false;

  // ============================================================
  // 🔥 РАЗМЕР ВИДЕО: ВЫБОР ИЗ ГОТОВЫХ ШАГОВ
  //
  // Все шаги пропорциональные: видео только увеличивается без искажений.
  //   0.0  = Auto (видео вписано целиком, по краям поля)
  //   1.0  = Full (видео заполняет весь экран)
  //   между ними 3 промежуточных шага.
  // Меньше Auto и больше Full нельзя. Это и есть «крайние края».
  //
  // Когда видео крупнее экрана, его можно двигать пальцем, чтобы выбрать,
  // какая часть кадра видна. Сдвиг ограничен так, чтобы у видео никогда
  // не появлялись пустые края.
  //
  // Щипок двумя пальцами тоже выбирает размер: после отпускания
  // видео «примагничивается» к ближайшему шагу.
  //
  // Сохраняется в post['fitModes'] в виде строки:
  //   'contain'                  → Auto
  //   'cover'                    → Full по центру
  //   'zoom:уровень:panX:panY'   → промежуточный шаг и/или сдвиг кадра
  // (старые версии приложения читают такие строки как contain)
  // ============================================================
  static const List<double> _sizeLevels = [0.0, 0.25, 0.5, 0.75, 1.0];

  double _sizeLevel = 0.0; // выбранный шаг
  double _panX = 0.0; // сдвиг кадра от -1 до 1 (доля от допустимого)
  double _panY = 0.0;

  double _coverScale = 1.0; // масштаб формата Full (по размеру экрана)
  double _viewW = 0;
  double _viewH = 0;
  double _videoW = 0; // размер видео в формате Auto
  double _videoH = 0;

  // Состояние жеста и анимации (то, что рисуется прямо сейчас)
  double _videoScale = 1.0;
  Offset _videoOffset = Offset.zero;
  bool _inGesture = false;
  bool _didPinch = false;

  double _gestureStartScale = 1.0;
  Offset _gestureStartOffset = Offset.zero;
  Offset _gestureStartFocal = Offset.zero;

  late final AnimationController _animController;
  Tween<double> _scaleTween = Tween<double>(begin: 1.0, end: 1.0);
  Tween<Offset> _offsetTween = Tween<Offset>(begin: Offset.zero, end: Offset.zero);

  bool get _isVideo => widget.mediaType == MediaUploadType.video;

  /// Есть ли вообще из чего выбирать (видео уже совпадает с экраном по пропорциям?)
  bool get _canResize => _coverScale > 1.01;

  double get _targetScale => 1.0 + _sizeLevel * (_coverScale - 1.0);

  double _maxPanX(double scale) => math.max(0.0, (_videoW * scale - _viewW) / 2);
  double _maxPanY(double scale) => math.max(0.0, (_videoH * scale - _viewH) / 2);

  Offset get _targetOffset {
    final double s = _targetScale;
    return Offset(_panX * _maxPanX(s), _panY * _maxPanY(s));
  }

  bool get _isAnimating => _animController.isAnimating;

  /// То, что рисуется прямо сейчас
  double get _renderScale => (_inGesture || _isAnimating) ? _videoScale : _targetScale;
  Offset get _renderOffset => (_inGesture || _isAnimating) ? _videoOffset : _targetOffset;

  /// Подпись и иконка кнопки размера
  String get _fitLabel {
    if (_isVideo) {
      if (_sizeLevel <= 0.01) return 'Auto';
      if (_sizeLevel >= 0.99) return 'Full';
      return '${(_sizeLevel * 100).round()}%';
    }
    return (_fitModeForIndex[_currentIndex] ?? BoxFit.contain) == BoxFit.contain
        ? 'Auto'
        : 'Full';
  }

  IconData get _fitIcon {
    if (_isVideo) {
      if (_sizeLevel <= 0.01) return Icons.aspect_ratio;
      if (_sizeLevel >= 0.99) return Icons.fullscreen;
      return Icons.zoom_out_map;
    }
    return (_fitModeForIndex[_currentIndex] ?? BoxFit.contain) == BoxFit.contain
        ? Icons.aspect_ratio
        : Icons.fullscreen;
  }

  /// Код размера видео для fitModes
  String get _videoLayoutCode {
    if (_sizeLevel <= 0.001) return 'contain';
    final bool noPan = _panX.abs() < 0.005 && _panY.abs() < 0.005;
    if (_sizeLevel >= 0.999 && noPan) return 'cover';
    return 'zoom:${_sizeLevel.toStringAsFixed(3)}:${_panX.toStringAsFixed(3)}:${_panY.toStringAsFixed(3)}';
  }

  @override
  void initState() {
    super.initState();
    _pageController = PageController();

    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
    )..addListener(() {
        if (!mounted) return;
        final t = Curves.easeOutCubic.transform(_animController.value);
        setState(() {
          _videoScale = _scaleTween.transform(t);
          _videoOffset = _offsetTween.transform(t) ?? Offset.zero;
        });
      });

    for (int i = 0; i < widget.selectedFiles.length; i++) {
      _fitModeForIndex[i] = BoxFit.contain;
      _transformations[i] = Matrix4.identity();
    }

    if (_isVideo && widget.selectedFiles.isNotEmpty) {
      _initVideoPlayer();
    }

    print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
    print('📱 [PREVIEW] ========== POST PREVIEW SCREEN INITIALIZED ==========');
    print('📱 [PREVIEW] Media type: ${widget.mediaType}');
    print('📱 [PREVIEW] Total files: ${widget.selectedFiles.length}');
    print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
  }

  @override
  void dispose() {
    _animController.dispose();
    _pageController.dispose();
    _transformationController.dispose();
    _moveTimer?.cancel();
    _videoController?.dispose();
    super.dispose();
  }

  Future<void> _initVideoPlayer() async {
    try {
      final file = widget.selectedFiles.first;
      _videoController = VideoPlayerController.file(file);

      await _videoController!.initialize();

      if (mounted) {
        setState(() {
          _isVideoInitialized = true;
        });
        _videoController!.play();
        _videoController!.setLooping(true);
        _isVideoPlaying = true;
      }

      print('✅ [VIDEO] Initialized, duration: ${_videoController!.value.duration}');
    } catch (e) {
      print('❌ [VIDEO] Failed to initialize: $e');
    }
  }

  void _toggleVideoPlayback() {
    if (_videoController == null || !_isVideoInitialized) return;

    setState(() {
      if (_videoController!.value.isPlaying) {
        _videoController!.pause();
        _isVideoPlaying = false;
      } else {
        _videoController!.play();
        _isVideoPlaying = true;
      }
    });
  }

  // ============================================================
  // 🔥 Выбор размера видео
  // ============================================================
  void _animateVideoTo(
    double scale,
    Offset offset, {
    double? fromScale,
    Offset? fromOffset,
  }) {
    _scaleTween = Tween<double>(begin: fromScale ?? _renderScale, end: scale);
    _offsetTween = Tween<Offset>(begin: fromOffset ?? _renderOffset, end: offset);
    _animController.forward(from: 0);
  }

  double _snapLevel(double raw) {
    double best = _sizeLevels.first;
    double bestDist = (raw - best).abs();
    for (final l in _sizeLevels) {
      final d = (raw - l).abs();
      if (d < bestDist) {
        best = l;
        bestDist = d;
      }
    }
    return best;
  }

  void _selectLevel(double level) {
    if (!_isVideo || !_canResize) return;
    if ((level - _sizeLevel).abs() < 0.01) return;

    final double fromScale = _renderScale;
    final Offset fromOffset = _renderOffset;

    HapticFeedback.selectionClick();
    setState(() => _sizeLevel = level);
    _animateVideoTo(_targetScale, _targetOffset, fromScale: fromScale, fromOffset: fromOffset);
  }

  /// Кнопка справа: по кругу Auto → 25% → 50% → 75% → Full → Auto
  void _cycleLevel() {
    int index = 0;
    double bestDist = double.infinity;
    for (int i = 0; i < _sizeLevels.length; i++) {
      final d = (_sizeLevels[i] - _sizeLevel).abs();
      if (d < bestDist) {
        bestDist = d;
        index = i;
      }
    }
    _selectLevel(_sizeLevels[(index + 1) % _sizeLevels.length]);
  }

  /// Не даём сдвинуть видео так, чтобы появились пустые края
  Offset _clampOffset(Offset o, double scale) {
    final double mx = _maxPanX(scale);
    final double my = _maxPanY(scale);
    return Offset(
      o.dx.clamp(-mx, mx).toDouble(),
      o.dy.clamp(-my, my).toDouble(),
    );
  }

  void _onVideoScaleStart(ScaleStartDetails details) {
    if (!_isVideoInitialized || !_canResize) return;

    _videoScale = _renderScale;
    _videoOffset = _renderOffset;
    _animController.stop();

    if (!_inGesture) _didPinch = false;
    _inGesture = true;

    _gestureStartScale = _videoScale;
    _gestureStartOffset = _videoOffset;
    _gestureStartFocal = details.localFocalPoint;
  }

  void _onVideoScaleUpdate(ScaleUpdateDetails details) {
    if (!_inGesture || _viewW == 0) return;
    if (details.pointerCount >= 2) _didPinch = true;

    final Offset center = Offset(_viewW / 2, _viewH / 2);

    // Размер ограничен жёстко: не меньше Auto и не больше Full
    final double newScale = (_gestureStartScale * details.scale)
        .clamp(1.0, math.max(1.0, _coverScale))
        .toDouble();

    // Точка видео под пальцами в начале жеста остаётся под пальцами
    final Offset f0 = _gestureStartFocal - center;
    final Offset p = (f0 - _gestureStartOffset) / _gestureStartScale;
    final Offset f1 = details.localFocalPoint - center;
    final Offset newOffset = _clampOffset(f1 - p * newScale, newScale);

    setState(() {
      _videoScale = newScale;
      _videoOffset = newOffset;
    });
  }

  void _onVideoScaleEnd(ScaleEndDetails details) {
    if (details.pointerCount > 0) return; // ждём, пока отпустят все пальцы
    if (!_inGesture) return;

    final double endScale = _videoScale;
    final Offset endOffset = _videoOffset;

    // Сдвиг запоминаем как долю от допустимого, чтобы он не зависел от размера экрана
    final double mx = _maxPanX(endScale);
    final double my = _maxPanY(endScale);
    final double px = mx > 0 ? (endOffset.dx / mx).clamp(-1.0, 1.0).toDouble() : _panX;
    final double py = my > 0 ? (endOffset.dy / my).clamp(-1.0, 1.0).toDouble() : _panY;

    // После щипка выбираем ближайший из готовых размеров
    double level = _sizeLevel;
    if (_didPinch && _coverScale > 1.0) {
      level = _snapLevel((endScale - 1.0) / (_coverScale - 1.0));
    }

    final bool levelChanged = (level - _sizeLevel).abs() > 0.01;
    if (levelChanged) HapticFeedback.selectionClick();

    _inGesture = false;
    setState(() {
      _sizeLevel = level;
      _panX = px;
      _panY = py;
    });

    _animateVideoTo(
      _targetScale,
      _targetOffset,
      fromScale: endScale,
      fromOffset: endOffset,
    );
  }

  void _toggleFitMode() {
    if (_isVideo) {
      _cycleLevel();
      return;
    }

    setState(() {
      final currentFit = _fitModeForIndex[_currentIndex] ?? BoxFit.contain;

      if (currentFit == BoxFit.contain) {
        _fitModeForIndex[_currentIndex] = BoxFit.cover;
      } else {
        _fitModeForIndex[_currentIndex] = BoxFit.contain;
        _transformations[_currentIndex] = Matrix4.identity();
        _transformationController.value = Matrix4.identity();
      }

      print('🔄 [PREVIEW] Toggle fit mode for image $_currentIndex: ${_fitModeForIndex[_currentIndex]}');
    });
  }

  void _saveTransformation() {
    _transformations[_currentIndex] = _transformationController.value;
  }

  void _resetTransformations() {
    setState(() {
      _transformations[_currentIndex] = Matrix4.identity();
      _transformationController.value = Matrix4.identity();
      _fitModeForIndex[_currentIndex] = BoxFit.contain;
      _isZoomed = false;
    });
    print('🔄 [PREVIEW] Reset transformations for image $_currentIndex');
  }

  void _navigateToCaption() {
    final List<String> fitModes = [];
    for (int i = 0; i < widget.selectedFiles.length; i++) {
      if (_isVideo && i == 0) {
        fitModes.add(_videoLayoutCode);
        continue;
      }
      final fit = _fitModeForIndex[i] ?? BoxFit.contain;
      fitModes.add(fit == BoxFit.contain ? 'contain' : 'cover');
    }

    print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
    print('📱 [PREVIEW] ========== NAVIGATING TO CAPTION ==========');
    print('📱 [PREVIEW] Media type: ${widget.mediaType}');
    print('📱 [PREVIEW] Total files: ${widget.selectedFiles.length}');
    print('📱 [PREVIEW] Tags count: ${_tags.length}');
    print('📱 [PREVIEW] fitModes: $fitModes');

    if (_tags.isNotEmpty) {
      print('📱 [PREVIEW] Tags details:');
      for (var tag in _tags) {
        print('   - id: ${tag.id}, x: ${tag.x}, y: ${tag.y}, url: ${tag.url}');
      }
    }
    print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => PostCaptionScreen(
          selectedFiles: widget.selectedFiles,
          fitModes: fitModes,
          tags: _tags,
          mediaType: widget.mediaType,
        ),
      ),
    ).then((_) {
      final currentUser = _auth.currentUser;
      if (currentUser != null) {
        _postController.refreshUserPosts(currentUser.uid);
      }
    });
  }

  void _onImageTap(double x, double y) {
    if (_tags.length >= maxTagsPerPost) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Maximum $maxTagsPerPost tags per post'),
          backgroundColor: Colors.orange,
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }

    print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
    print('📍 [PREVIEW] ========== ADDING NEW TAG ==========');
    print('📍 [PREVIEW] Image index: $_currentIndex');
    print('📍 [PREVIEW] Tap position: ($x, $y) (percentage)');
    print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');

    setState(() {
      _tapX = x;
      _tapY = y;
    });

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => TagEditorWidget(
        x: x,
        y: y,
        onSave: (tag) {
          setState(() {
            final tagWithIndex = PostTag(
              id: '${tag.id}_$_currentIndex',
              x: tag.x,
              y: tag.y,
              url: tag.url,
              platform: tag.platform,
              displayName: tag.displayName,
            );
            _tags.add(tagWithIndex);
            _tapX = null;
            _tapY = null;

            print('✅ [PREVIEW] Tag added successfully!');
            print('   - id: ${tagWithIndex.id}');
            print('   - Total tags now: ${_tags.length}');
          });
        },
        onCancel: () {
          setState(() {
            _tapX = null;
            _tapY = null;
          });
          print('❌ [PREVIEW] Tag addition cancelled');
        },
      ),
    );
  }

  void _onTagMoved(PostTag tag, double newX, double newY) {
    print('📍 [PREVIEW] Tag moved: ${tag.id} -> ($newX, $newY)');
    tag.updatePosition(newX, newY);

    if (!_isMoving) {
      _isMoving = true;
      _moveTimer?.cancel();
      _moveTimer = Timer(const Duration(milliseconds: 100), () {
        if (mounted) {
          setState(() {
            _isMoving = false;
          });
        }
      });
    }
  }

  Widget _buildMediaItem(File file, BoxFit fitMode, int index) {
    final tagsForThisImage = _tags.where((tag) => tag.id.contains('_$index')).toList();

    if (_isVideo) {
      return _buildVideoItem(file, fitMode, tagsForThisImage);
    } else {
      return _buildImageItem(file, fitMode, tagsForThisImage);
    }
  }

  Matrix4 _matrix(Offset offset, double scale) {
    return Matrix4.translationValues(offset.dx, offset.dy, 0.0)
        .multiplied(Matrix4.diagonal3Values(scale, scale, 1.0));
  }

  Widget _buildVideoItem(File file, BoxFit fitMode, List<PostTag> tagsForThisImage) {
    if (!_isVideoInitialized || _videoController == null) {
      return Container(
        color: Colors.black,
        child: const Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(color: Colors.white),
              SizedBox(height: 16),
              Text('Loading video...', style: TextStyle(color: Colors.white)),
            ],
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final double sw = constraints.maxWidth;
        final double sh = constraints.maxHeight;
        final double ar = _videoController!.value.aspectRatio;

        // Размер видео в формате Auto (вписано целиком)
        final double dw;
        final double dh;
        if (sw / sh > ar) {
          dh = sh;
          dw = sh * ar;
        } else {
          dw = sw;
          dh = sw / ar;
        }

        _viewW = sw;
        _viewH = sh;
        _videoW = dw;
        _videoH = dh;
        // Во сколько раз нужно увеличить, чтобы видео заполнило экран (Full)
        _coverScale = math.max(sw / dw, sh / dh);

        final double rs = _renderScale;
        final Offset ro = _renderOffset;

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _toggleVideoPlayback,
          onScaleStart: _onVideoScaleStart,
          onScaleUpdate: _onVideoScaleUpdate,
          onScaleEnd: _onVideoScaleEnd,
          child: Container(
            color: Colors.black,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRect(
                  child: Center(
                    child: Transform(
                      alignment: Alignment.center,
                      transform: _matrix(ro, rs),
                      child: SizedBox(
                        width: dw,
                        height: dh,
                        child: VideoPlayer(_videoController!),
                      ),
                    ),
                  ),
                ),

                // Ссылки лежат в координатах экрана и не зависят от размера видео
                if (tagsForThisImage.isNotEmpty)
                  PostTagsOverlay(
                    tags: tagsForThisImage,
                    isVisible: true,
                    onTagTap: (tag) {
                      print('🔗 [PREVIEW] Tag tapped: ${tag.url}');
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => WebViewScreen(
                            url: tag.url,
                            title: tag.displayName,
                          ),
                        ),
                      );
                    },
                    onTagMoved: _onTagMoved,
                  ),

                IgnorePointer(
                  child: Center(
                    child: AnimatedOpacity(
                      opacity: _isVideoPlaying ? 0.0 : 0.7,
                      duration: const Duration(milliseconds: 300),
                      child: Icon(
                        Icons.play_arrow,
                        color: Colors.white.withOpacity(0.6),
                        size: 60,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildImageItem(File file, BoxFit fitMode, List<PostTag> tagsForThisImage) {
    final isFullScreen = fitMode == BoxFit.cover;

    return Container(
      color: Colors.black,
      child: isFullScreen
          ? _buildFullImage(file, tagsForThisImage)
          : _buildAutoImage(file, tagsForThisImage),
    );
  }

  Widget _buildAutoImage(File file, List<PostTag> tagsForThisImage) {
    return Center(
      child: AspectRatio(
        aspectRatio: 9 / 16,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.file(
              file,
              fit: BoxFit.contain,
              width: double.infinity,
              height: double.infinity,
            ),
            if (tagsForThisImage.isNotEmpty)
              PostTagsOverlay(
                tags: tagsForThisImage,
                isVisible: true,
                onTagTap: (tag) {
                  print('🔗 [PREVIEW] Tag tapped: ${tag.url}');
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => WebViewScreen(
                        url: tag.url,
                        title: tag.displayName,
                      ),
                    ),
                  );
                },
                onTagMoved: _onTagMoved,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFullImage(File file, List<PostTag> tagsForThisImage) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fill(
          child: Image.file(
            file,
            fit: BoxFit.cover,
          ),
        ),
        if (tagsForThisImage.isNotEmpty)
          PostTagsOverlay(
            tags: tagsForThisImage,
            isVisible: true,
            onTagTap: (tag) {
              print('🔗 [PREVIEW] Tag tapped: ${tag.url}');
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => WebViewScreen(
                    url: tag.url,
                    title: tag.displayName,
                  ),
                ),
              );
            },
            onTagMoved: _onTagMoved,
          ),
      ],
    );
  }

  /// Выбор размера видео: 5 шагов от Auto до Full
  Widget _buildSizeSelector() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withOpacity(0.45),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: List.generate(_sizeLevels.length, (i) {
          final double level = _sizeLevels[i];
          final bool selected = (level - _sizeLevel).abs() < 0.01;
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _selectLevel(level),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                width: 14,
                height: 10.0 + 5.0 * i,
                decoration: BoxDecoration(
                  color: selected ? Colors.white : Colors.white.withOpacity(0.35),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          // Основной контент
          Positioned.fill(
            child: PageView.builder(
              controller: _pageController,
              scrollDirection: Axis.horizontal,
              // У видео одна страница, а горизонтальный свайп мешал бы перемещению
              physics: _isVideo ? const NeverScrollableScrollPhysics() : null,
              itemCount: widget.selectedFiles.length,
              onPageChanged: (index) {
                setState(() {
                  _currentIndex = index;
                  _transformationController.value = _transformations[index] ?? Matrix4.identity();
                  _isZoomed = false;
                });
                print('📄 [PREVIEW] Page changed to index: $index');
              },
              itemBuilder: (context, index) {
                final file = widget.selectedFiles[index];
                final currentFit = _fitModeForIndex[index] ?? BoxFit.contain;

                return _buildMediaItem(file, currentFit, index);
              },
            ),
          ),

          // Верхняя панель - стрелка + Next
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: Container(
              padding: EdgeInsets.only(
                top: MediaQuery.of(context).padding.top,
                left: 8,
                right: 16,
                bottom: 8,
              ),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withOpacity(0.4),
                    Colors.transparent,
                  ],
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.arrow_back, color: Colors.white, size: 28),
                    splashColor: Colors.transparent,
                    highlightColor: Colors.transparent,
                  ),

                  // 🔥 КНОПКА NEXT — ВСЕГДА БЕЛАЯ
                  GestureDetector(
                    onTap: _navigateToCaption,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Next',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (_tags.isNotEmpty) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: Colors.white.withOpacity(0.2),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${_tags.length}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          // 🔥 ПРАВАЯ ПАНЕЛЬ — ВСЁ БЕЛОЕ, БЕЗ ТЕНИ
          Positioned(
            right: 16,
            bottom: 120,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Размер: Auto / 25% / 50% / 75% / Full
                _buildRightIcon(
                  icon: _fitIcon,
                  label: _fitLabel,
                  onTap: _toggleFitMode,
                ),

                const SizedBox(height: 24),

                // Add Link
                _buildRightIcon(
                  icon: Icons.link,
                  label: 'Link',
                  onTap: () => _onImageTap(0.5, 0.5),
                ),

                if (_tags.isNotEmpty) ...[
                  const SizedBox(height: 24),
                  _buildRightIcon(
                    icon: Icons.local_offer,
                    label: '${_tags.length}',
                    onTap: () {},
                  ),
                ],
              ],
            ),
          ),

          // Выбор размера видео (только если есть из чего выбирать)
          if (_isVideo && _isVideoInitialized && _canResize)
            Positioned(
              bottom: 40 + MediaQuery.of(context).padding.bottom,
              left: 0,
              right: 0,
              child: Center(child: _buildSizeSelector()),
            ),

          // Индикаторы карусели
          if (widget.selectedFiles.length > 1 && !_isVideo)
            Positioned(
              bottom: 70,
              left: 0,
              right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacity(0.4),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: List.generate(
                      widget.selectedFiles.length,
                      (index) => Container(
                        width: 8,
                        height: 8,
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _currentIndex == index
                              ? Colors.white
                              : Colors.white.withOpacity(0.3),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  // 🔥 ИКОНКА СПРАВА — БЕЛАЯ, БЕЗ ТЕНИ
  Widget _buildRightIcon({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            color: Colors.white,
            size: 32,
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}