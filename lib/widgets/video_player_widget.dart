// lib/widgets/video_player_widget.dart

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_spinkit/flutter_spinkit.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:cached_network_image/cached_network_image.dart';

import 'post_zoom_route.dart';

class VideoPlayerWidget extends StatefulWidget {
  final String videoUrl;
  final bool showControls;
  final bool isVisible;
  final String? thumbnailUrl;

  /// Для старых постов: cover = Full, contain = Auto
  final BoxFit fit;

  /// Размер, который выбрал автор: 0.0 = Auto (видео вписано целиком),
  /// 1.0 = Full (видео на весь экран), между ними пропорциональные шаги.
  /// Если не задан, берётся из [fit].
  final double? sizeLevel;

  /// Положение кадра, которое выбрал автор, от -1 до 1.
  /// 0 = по центру, ±1 = до края видео. Работает только когда видео крупнее экрана.
  final double panX;
  final double panY;

  const VideoPlayerWidget({
    super.key,
    required this.videoUrl,
    this.showControls = true,
    this.isVisible = true,
    this.thumbnailUrl,
    this.fit = BoxFit.cover,
    this.sizeLevel,
    this.panX = 0.0,
    this.panY = 0.0,
  });

  @override
  State<VideoPlayerWidget> createState() => _VideoPlayerWidgetState();
}

class _VideoPlayerWidgetState extends State<VideoPlayerWidget>
    with SingleTickerProviderStateMixin {
  VideoPlayerController? _controller;
  bool _isInitialized = false;
  bool _isPlaying = false;
  bool _isPausedByUser = false;
  // пауза из-за того, что пост тянут пальцем
  bool _pausedByDrag = false;

  // ============================================================
  // 🔥 ЩИПОК ЗРИТЕЛЯ (как в Instagram / TikTok)
  // Базовое положение видео задаёт автор (sizeLevel + pan).
  // Зритель может приблизить видео двумя пальцами и посмотреть детали,
  // а как только пальцы отпущены, видео плавно возвращается
  // в исходное положение автора. Ничего не «защёлкивается».
  // ============================================================
  static const double _maxPinchZoom = 4.0;

  double _pinchZoom = 1.0;
  Offset _pinchOffset = Offset.zero;
  bool _isPinching = false;

  double _pinchStartZoom = 1.0;
  Offset _pinchStartOffset = Offset.zero;
  Offset _pinchStartFocal = Offset.zero;

  double _viewW = 0;
  double _viewH = 0;

  // Размер обложки: по нему видео раскладывается с самого первого кадра,
  // ещё до загрузки (у обложки те же пропорции, что у видео)
  Size? _thumbSize;
  ImageStream? _thumbStream;
  ImageStreamListener? _thumbListener;

  late final AnimationController _backCtrl;
  Tween<double> _zoomTween = Tween<double>(begin: 1.0, end: 1.0);
  Tween<Offset> _offsetTween = Tween<Offset>(begin: Offset.zero, end: Offset.zero);

  /// Уровень размера автора: 0 = Auto, 1 = Full
  double get _baseLevel =>
      (widget.sizeLevel ?? (widget.fit == BoxFit.cover ? 1.0 : 0.0)).clamp(0.0, 1.0).toDouble();

  Matrix4 _matrix(Offset offset, double scale) {
    return Matrix4.translationValues(offset.dx, offset.dy, 0.0)
        .multiplied(Matrix4.diagonal3Values(scale, scale, 1.0));
  }

  @override
  void initState() {
    super.initState();

    _backCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
    )..addListener(() {
        if (!mounted || _isPinching) return;
        final t = Curves.easeOutCubic.transform(_backCtrl.value);
        setState(() {
          _pinchZoom = _zoomTween.transform(t);
          _pinchOffset = _offsetTween.transform(t) ?? Offset.zero;
        });
      });

    PostZoom.dragging.addListener(_onPostDrag);
    _resolveThumbSize();
    _initVideo();
  }

  // Тянут пост: пауза на том же кадре. Вернули на место: играем дальше.
  void _onPostDrag() {
    if (_controller == null || !_isInitialized) return;

    if (PostZoom.dragging.value) {
      if (widget.isVisible && _controller!.value.isPlaying) {
        _pausedByDrag = true;
        _controller!.pause();
      }
    } else if (_pausedByDrag) {
      _pausedByDrag = false;
      if (widget.isVisible && !_isPausedByUser) _controller!.play();
    }
  }

  @override
  void didUpdateWidget(VideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.thumbnailUrl != widget.thumbnailUrl) {
      _resolveThumbSize();
    }

    // Другой пост или автор поменял размер: сбрасываем зум зрителя
    if (oldWidget.videoUrl != widget.videoUrl ||
        oldWidget.fit != widget.fit ||
        oldWidget.sizeLevel != widget.sizeLevel ||
        oldWidget.panX != widget.panX ||
        oldWidget.panY != widget.panY) {
      _backCtrl.stop();
      _isPinching = false;
      _pinchZoom = 1.0;
      _pinchOffset = Offset.zero;
    }

    if (oldWidget.videoUrl != widget.videoUrl) {
      _disposeAndReset().then((_) {
        _initVideo();
      });
      return;
    }

    if (oldWidget.isVisible != widget.isVisible) {
      _handleVisibilityChange(widget.isVisible);
    }
  }

  Future<void> _disposeAndReset() async {
    _isInitialized = false;
    _isPlaying = false;

    if (_controller != null) {
      final controllerToDispose = _controller;
      _controller = null;

      try {
        await controllerToDispose?.pause();
        await controllerToDispose?.dispose();
        print('🧹 [VIDEO] Released MediaCodec buffers successfully');
      } catch (e) {
        print('⚠️ [VIDEO] Error releasing controller: $e');
      }
    }
  }

  void _handleVisibilityChange(bool isVisible) {
    if (_controller == null || !_isInitialized) return;

    if (isVisible) {
      // ⚡ Пост вернулся на экран — играем, если пользователь не ставил паузу
      if (!_isPausedByUser) {
        _controller!.play();
        if (mounted) setState(() => _isPlaying = true);
      }
    } else {
      // ⏸️ Пост ушёл — пауза и сброс в начало. _isPausedByUser НЕ трогаем!
      _controller!.pause();
      // пока пост тянут, в начало не перематываем
      if (!PostZoom.dragging.value) _controller!.seekTo(Duration.zero);
      if (mounted) setState(() => _isPlaying = false);
    }
  }

  Future<void> _initVideo() async {
    try {
      print('📹 [VIDEO] Starting initialization: ${widget.videoUrl}');

      VideoPlayerController controller;

      if (widget.videoUrl.startsWith('http')) {
        final fileInfo = await DefaultCacheManager().getFileFromCache(widget.videoUrl);

        if (fileInfo != null) {
          print('⚡ [VIDEO] Found in cache! Loading from disk.');
          controller = VideoPlayerController.file(
            fileInfo.file,
            videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
          );
        } else {
          // ⚡ Только стрим. Параллельную загрузку в кэш НЕ запускаем,
          // чтобы она не отнимала канал у воспроизведения.
          print('🌐 [VIDEO] Streaming over HTTP...');
          controller = VideoPlayerController.networkUrl(
            Uri.parse(widget.videoUrl),
            videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
          );
        }
      } else {
        controller = VideoPlayerController.file(
          File(widget.videoUrl),
          videoPlayerOptions: VideoPlayerOptions(mixWithOthers: true),
        );
      }

      _controller = controller;
      await controller.initialize();

      if (!mounted) return;

      controller.setVolume(1.0);
      controller.setLooping(true);

      // ⚡ Показываем видео сразу после инициализации, не ждём play()
      final bool shouldPlay = widget.isVisible && !_isPausedByUser;
      setState(() {
        _isInitialized = true;
        _isPlaying = shouldPlay;
      });
      if (shouldPlay) {
        // видео догрузилось, пока пост тянут: запустим, когда отпустят
        if (PostZoom.dragging.value) {
          _pausedByDrag = true;
        } else {
          unawaited(controller.play());
        }
      }

      // Докачиваем в кэш уже ПОСЛЕ старта воспроизведения (если файла там ещё нет)
      if (widget.videoUrl.startsWith('http')) {
        unawaited(DefaultCacheManager()
            .downloadFile(widget.videoUrl)
            .then((_) {}, onError: (_) {}));
      }

      print('✅ [VIDEO] Initialized successfully');
    } catch (e) {
      print('❌ [VIDEO] Error initializing controller: $e');
      if (mounted) {
        setState(() {
          _isInitialized = false;
        });
      }
    }
  }

  void _togglePlayback() {
    if (_controller == null || !_isInitialized) return;

    if (_isPlaying) {
      _controller!.pause();
      setState(() {
        _isPlaying = false;
        _isPausedByUser = true; // 🔥 Пользователь сам поставил паузу
      });
    } else {
      _controller!.play();
      setState(() {
        _isPlaying = true;
        _isPausedByUser = false; // 🔥 Пользователь снял паузу
      });
    }
  }

  // ============================================================
  // 🔥 Жесты щипка (двумя пальцами): временный зум с возвратом
  // ============================================================
  void _onPinchStart(ScaleStartDetails details) {
    if (!_isInitialized) return;
    _backCtrl.stop();
    _isPinching = true;
    // Если зум ещё возвращался, продолжаем с текущего положения, без рывка
    _pinchStartZoom = _pinchZoom;
    _pinchStartOffset = _pinchOffset;
    _pinchStartFocal = details.localFocalPoint;
  }

  void _onPinchUpdate(ScaleUpdateDetails details) {
    // Один палец не трогаем
    if (!_isPinching || details.pointerCount < 2 || _viewW == 0) return;

    final Offset center = Offset(_viewW / 2, _viewH / 2);
    final double z =
        (_pinchStartZoom * details.scale).clamp(1.0, _maxPinchZoom).toDouble();

    // Точка видео под пальцами в начале жеста должна остаться под пальцами
    final Offset f0 = _pinchStartFocal - center;
    final Offset p = (f0 - _pinchStartOffset) / _pinchStartZoom;
    final Offset f1 = details.localFocalPoint - center;

    setState(() {
      _pinchZoom = z;
      _pinchOffset = f1 - p * z;
    });
  }

  void _onPinchEnd(ScaleEndDetails details) {
    // Остался хотя бы один палец: ждём, пока отпустят все
    if (details.pointerCount > 0) return;
    if (!_isPinching) return;
    _isPinching = false;

    // Возвращаем видео в исходное положение
    _zoomTween = Tween<double>(begin: _pinchZoom, end: 1.0);
    _offsetTween = Tween<Offset>(begin: _pinchOffset, end: Offset.zero);
    _backCtrl.forward(from: 0);
  }

  // ============================================================
  // Размер обложки
  // ============================================================
  void _resolveThumbSize() {
    _disposeThumbListener();
    _thumbSize = null;

    final url = widget.thumbnailUrl;
    if (url == null || url.isEmpty) return;

    final stream = CachedNetworkImageProvider(url).resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener((ImageInfo info, bool _) {
      final size = Size(info.image.width.toDouble(), info.image.height.toDouble());
      info.dispose();
      if (mounted) setState(() => _thumbSize = size);
      stream.removeListener(listener);
      if (identical(_thumbStream, stream)) {
        _thumbStream = null;
        _thumbListener = null;
      }
    }, onError: (Object _, StackTrace? __) {});

    _thumbStream = stream;
    _thumbListener = listener;
    stream.addListener(listener);
  }

  void _disposeThumbListener() {
    if (_thumbStream != null && _thumbListener != null) {
      _thumbStream!.removeListener(_thumbListener!);
    }
    _thumbStream = null;
    _thumbListener = null;
  }

  /// Размер содержимого: видео, когда оно готово, иначе обложка
  Size? _contentSize(BoxConstraints constraints) {
    if (_isInitialized && _controller != null) {
      final videoSize = _controller!.value.size;
      final videoAspectRatio = _controller!.value.aspectRatio;

      var width = videoSize.width;
      var height = videoSize.height;

      // Если видео по метаданным альбомное (aspectRatio > 1),
      // но контейнер вертикальный (высота > ширина), меняем размеры местами,
      // чтобы исключить горизонтальное сплющивание.
      final bool isContainerPortrait = constraints.maxHeight > constraints.maxWidth;
      final bool isVideoReportedLandscape = videoAspectRatio > 1;
      if (isVideoReportedLandscape && isContainerPortrait) {
        width = videoSize.height;
        height = videoSize.width;
      }

      if (width > 0 && height > 0) return Size(width, height);
    }
    return _thumbSize;
  }

  @override
  void dispose() {
    print('🗑️ [VIDEO] Disposing widget state');
    PostZoom.dragging.removeListener(_onPostDrag);
    _disposeThumbListener();
    _backCtrl.dispose();
    _disposeAndReset();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        TapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
          () => TapGestureRecognizer(),
          (TapGestureRecognizer t) {
            t.onTap = _togglePlayback;
          },
        ),
        _TwoFingerScaleRecognizer:
            GestureRecognizerFactoryWithHandlers<_TwoFingerScaleRecognizer>(
          () => _TwoFingerScaleRecognizer(),
          (_TwoFingerScaleRecognizer r) {
            r
              ..onStart = _onPinchStart
              ..onUpdate = _onPinchUpdate
              ..onEnd = _onPinchEnd;
          },
        ),
      },
      child: Container(
        color: Colors.black,
        child: Stack(
          alignment: Alignment.center,
          fit: StackFit.expand,
          children: [
            // 1+2. Обложка и видео в ОДНОЙ раскладке. Размер и положение,
            // которые выбрал автор, видны уже с первого кадра, а когда видео
            // загрузится, оно встаёт ровно на место обложки, без прыжка.
            Positioned.fill(
              child: ClipRect(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final Size? contentSize = _contentSize(constraints);
                    if (contentSize == null) return const SizedBox.shrink();

                    final double width = contentSize.width;
                    final double height = contentSize.height;
                    final double cw = constraints.maxWidth;
                    final double ch = constraints.maxHeight;

                    // Размер в формате Auto и во сколько раз его нужно
                    // увеличить, чтобы заполнить экран (Full)
                    final double sContain = math.min(cw / width, ch / height);
                    final double sCover = math.max(cw / width, ch / height);
                    final double dispW = width * sContain;
                    final double dispH = height * sContain;
                    final double maxZoom =
                        sContain > 0 ? math.max(1.0, sCover / sContain) : 1.0;

                    _viewW = cw;
                    _viewH = ch;

                    // Базовое положение от автора: пропорциональный размер
                    // между Auto и Full и сдвиг кадра без пустых краёв
                    final double baseScale = 1.0 + _baseLevel * (maxZoom - 1.0);
                    final double maxPanX = math.max(0.0, (dispW * baseScale - cw) / 2);
                    final double maxPanY = math.max(0.0, (dispH * baseScale - ch) / 2);
                    final Offset baseOffset = Offset(
                      widget.panX.clamp(-1.0, 1.0).toDouble() * maxPanX,
                      widget.panY.clamp(-1.0, 1.0).toDouble() * maxPanY,
                    );

                    final Widget content = Stack(
                      fit: StackFit.expand,
                      children: [
                        if (widget.thumbnailUrl != null)
                          FittedBox(
                            fit: BoxFit.contain,
                            child: SizedBox(
                              width: width,
                              height: height,
                              child: CachedNetworkImage(
                                imageUrl: widget.thumbnailUrl!,
                                fit: BoxFit.contain,
                                fadeInDuration: Duration.zero,
                                fadeOutDuration: Duration.zero,
                                errorWidget: (_, __, ___) => const SizedBox.shrink(),
                              ),
                            ),
                          ),
                        if (_isInitialized && _controller != null)
                          FittedBox(
                            fit: BoxFit.contain,
                            child: SizedBox(
                              width: width,
                              height: height,
                              child: VideoPlayer(_controller!),
                            ),
                          ),
                      ],
                    );

                    // Внешний слой: временный зум зрителя (возвращается назад).
                    // Внутренний слой: размер, который выбрал автор.
                    return Transform(
                      alignment: Alignment.center,
                      transform: _matrix(_pinchOffset, _pinchZoom),
                      child: Transform(
                        alignment: Alignment.center,
                        transform: _matrix(baseOffset, baseScale),
                        child: content,
                      ),
                    );
                  },
                ),
              ),
            ),

            // 3. Индикатор загрузки (крутится, пока не инициализировано)
            if (!_isInitialized)
              const Center(
                child: SpinKitThreeBounce(
                  color: Colors.white70,
                  size: 26.0,
                ),
              ),

            // 4. 🔥 ИКОНКА PLAY — ТОЛЬКО если пользователь сам нажал паузу!
            if (_isInitialized && _isPausedByUser && widget.showControls)
              Icon(
                Icons.play_arrow,
                color: Colors.white.withAlpha(216),
                size: 110,
              ),
          ],
        ),
      ),
    );
  }
}

/// Распознаватель щипка, который «забирает» жест, как только на видео
/// легли два пальца. Благодаря этому лента (вертикальная прокрутка)
/// не начинает листаться во время щипка.
class _TwoFingerScaleRecognizer extends ScaleGestureRecognizer {
  _TwoFingerScaleRecognizer({super.debugOwner});

  final Set<int> _activePointers = <int>{};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _activePointers.add(event.pointer);
    if (_activePointers.length >= 2) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _activePointers.remove(event.pointer);
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _activePointers.clear();
    super.didStopTrackingLastPointer(pointer);
  }
}