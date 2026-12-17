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
  // 🔥 СВОБОДНЫЙ ЗУМ И ПЕРЕМЕЩЕНИЕ ВИДЕО
  // _videoScale  — множитель относительно формата Auto (1.0 = вписано целиком)
  // _videoOffset — сдвиг от центра экрана в логических пикселях
  // Значения НЕ сбрасываются после жеста — видео остаётся там, где вы его оставили.
  // Кнопка Auto/Full внизу справа плавно возвращает к готовым форматам.
  // ============================================================
  double _videoScale = 1.0;
  Offset _videoOffset = Offset.zero;
  double _coverScale = 1.0; // масштаб формата Full (считается по размеру экрана)
  double _viewW = 0;
  double _viewH = 0;
  double _videoW = 0; // размер видео в формате Auto
  double _videoH = 0;

  bool _videoCustom = false; // пользователь настроил размер вручную

  // Состояние жеста
  double _gestureStartScale = 1.0;
  Offset _gestureStartOffset = Offset.zero;
  Offset _gestureStartFocal = Offset.zero;

  // Анимация перехода к Auto / Full
  late final AnimationController _animController;
  Tween<double> _scaleTween = Tween<double>(begin: 1.0, end: 1.0);
  Tween<Offset> _offsetTween = Tween<Offset>(begin: Offset.zero, end: Offset.zero);

  static const double _minScale = 0.5;
  double get _maxScale => math.max(3.0, _coverScale * 3);

  bool get _isVideo => widget.mediaType == MediaUploadType.video;

  /// Видео сейчас в формате Full?
  bool get _videoIsCover =>
      !_videoCustom && (_fitModeForIndex[_currentIndex] ?? BoxFit.contain) == BoxFit.cover;

  /// Подпись и иконка кнопки формата
  String get _fitLabel {
    if (_isVideo && _videoCustom) return 'Free';
    return (_fitModeForIndex[_currentIndex] ?? BoxFit.contain) == BoxFit.contain
        ? 'Auto'
        : 'Full';
  }

  IconData get _fitIcon {
    if (_isVideo && _videoCustom) return Icons.open_with;
    return (_fitModeForIndex[_currentIndex] ?? BoxFit.contain) == BoxFit.contain
        ? Icons.aspect_ratio
        : Icons.fullscreen;
  }

  /// Параметры трансформации видео для сохранения вместе с постом.
  /// dx/dy — доля от ширины/высоты экрана, чтобы на любом устройстве
  /// видео ложилось одинаково.
  Map<String, double> get videoTransform => {
        'scale': _videoScale,
        'dx': _viewW > 0 ? _videoOffset.dx / _viewW : 0.0,
        'dy': _viewH > 0 ? _videoOffset.dy / _viewH : 0.0,
      };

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
  // 🔥 Жесты: щипок = масштаб, перетаскивание = перемещение
  // ============================================================
  void _animateVideoTo(double scale, Offset offset) {
    _scaleTween = Tween<double>(begin: _videoScale, end: scale);
    _offsetTween = Tween<Offset>(begin: _videoOffset, end: offset);
    _animController.forward(from: 0);
  }

  /// Не даём унести видео полностью за экран
  Offset _clampOffset(Offset o, double scale) {
    final double maxX = math.max(0.0, (_videoW * scale + _viewW) / 2 - 80);
    final double maxY = math.max(0.0, (_videoH * scale + _viewH) / 2 - 80);
    return Offset(
      o.dx.clamp(-maxX, maxX).toDouble(),
      o.dy.clamp(-maxY, maxY).toDouble(),
    );
  }

  void _onVideoScaleStart(ScaleStartDetails details) {
    if (!_isVideoInitialized) return;
    _animController.stop();
    _gestureStartScale = _videoScale;
    _gestureStartOffset = _videoOffset;
    _gestureStartFocal = details.localFocalPoint;
  }

  void _onVideoScaleUpdate(ScaleUpdateDetails details) {
    if (!_isVideoInitialized || _viewW == 0) return;

    final Offset center = Offset(_viewW / 2, _viewH / 2);

    final double newScale =
        (_gestureStartScale * details.scale).clamp(_minScale, _maxScale).toDouble();

    // Точка видео под пальцами в момент старта жеста…
    final Offset f0 = _gestureStartFocal - center;
    final Offset p = (f0 - _gestureStartOffset) / _gestureStartScale;
    // …должна остаться под пальцами и сейчас
    final Offset f1 = details.localFocalPoint - center;
    final Offset newOffset = _clampOffset(f1 - p * newScale, newScale);

    setState(() {
      _videoScale = newScale;
      _videoOffset = newOffset;
      _videoCustom = true;
    });
  }

  void _onVideoScaleEnd(ScaleEndDetails details) {
    if (details.pointerCount > 0) return; // ждём, пока отпустят все пальцы

    // Если случайно попали почти ровно в Auto или Full, аккуратно «защёлкиваем»
    final bool nearOffset = _videoOffset.distance < 6;
    final bool nearAuto = (_videoScale - 1.0).abs() < 0.03 && nearOffset;
    final bool nearCover = (_videoScale - _coverScale).abs() < 0.03 && nearOffset;

    if (nearAuto || nearCover) {
      HapticFeedback.selectionClick();
      _animateVideoTo(nearCover ? _coverScale : 1.0, Offset.zero);
      setState(() {
        _videoCustom = false;
        _fitModeForIndex[_currentIndex] = nearCover ? BoxFit.cover : BoxFit.contain;
      });
    }
    // Иначе ничего не сбрасываем: видео остаётся там, где его оставили
  }

  void _toggleFitMode() {
    if (_isVideo) {
      // Free или Full -> Auto, Auto -> Full
      final bool toCover = !_videoCustom &&
          (_fitModeForIndex[_currentIndex] ?? BoxFit.contain) == BoxFit.contain;

      _animateVideoTo(toCover ? _coverScale : 1.0, Offset.zero);
      setState(() {
        _videoCustom = false;
        _fitModeForIndex[_currentIndex] = toCover ? BoxFit.cover : BoxFit.contain;
      });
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
      BoxFit fit = _fitModeForIndex[i] ?? BoxFit.contain;
      // Для видео: если размер подогнан вручную, считаем «cover», когда он не меньше Full
      if (_isVideo && i == 0 && _videoCustom) {
        fit = _videoScale >= _coverScale - 0.01 ? BoxFit.cover : BoxFit.contain;
      }
      fitModes.add(fit == BoxFit.contain ? 'contain' : 'cover');
    }

    print('━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━');
    print('📱 [PREVIEW] ========== NAVIGATING TO CAPTION ==========');
    print('📱 [PREVIEW] Media type: ${widget.mediaType}');
    print('📱 [PREVIEW] Total files: ${widget.selectedFiles.length}');
    print('📱 [PREVIEW] Tags count: ${_tags.length}');
    if (_isVideo) print('📱 [PREVIEW] Video transform: $videoTransform');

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
          // TODO: добавьте в PostCaptionScreen необязательный параметр
          // `Map<String, double>? videoTransform` и раскомментируйте строку:
          // videoTransform: _isVideo ? videoTransform : null,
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
        // Во сколько раз нужно увеличить, чтобы видео заполнило экран (формат Full)
        _coverScale = math.max(sw / dw, sh / dh);

        // В режиме Full при первом показе подгоняем масштаб под реальный размер экрана
        if (_videoIsCover && !_animController.isAnimating && (_videoScale - _coverScale).abs() > 0.001) {
          _videoScale = _coverScale;
        }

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
                      transform: Matrix4.identity()
                        ..translate(_videoOffset.dx, _videoOffset.dy)
                        ..scale(_videoScale, _videoScale),
                      child: SizedBox(
                        width: dw,
                        height: dh,
                        child: VideoPlayer(_videoController!),
                      ),
                    ),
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
                // Auto / Full / Free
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