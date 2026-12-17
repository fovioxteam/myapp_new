// lib/widgets/video_player_widget.dart

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter_spinkit/flutter_spinkit.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:cached_network_image/cached_network_image.dart';

class VideoPlayerWidget extends StatefulWidget {
  final String videoUrl;
  final bool showControls;
  final bool isVisible;
  final String? thumbnailUrl;
  final BoxFit fit;

  const VideoPlayerWidget({
    super.key,
    required this.videoUrl,
    this.showControls = true,
    this.isVisible = true,
    this.thumbnailUrl,
    this.fit = BoxFit.cover,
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

  // ============================================================
  // 🔥 PINCH-ФОРМАТ (Auto ↔ Full), как в превью и в YouTube
  // Начальный формат задаёт автор поста (widget.fit).
  // Зритель двумя пальцами может плавно переключить его:
  //   множитель 1.0      = Auto (видео целиком, по краям поля)
  //   множитель _maxZoom = Full (видео заполняет экран)
  // Дальше этих пределов увеличить или уменьшить нельзя.
  // После отпускания видео «примагничивается» к ближайшему формату.
  // При переходе к другому посту формат снова берётся у автора.
  // ============================================================
  late bool _fitCover = widget.fit == BoxFit.cover;
  double _zoom = 1.0;          // множитель во время жеста/анимации
  double _maxZoom = 1.0;       // множитель формата Full (считается по размеру экрана)
  double _zoomAtStart = 1.0;
  bool _isPinching = false;
  late final AnimationController _zoomCtrl;
  Tween<double> _zoomTween = Tween<double>(begin: 1.0, end: 1.0);

  /// Множитель, который нужно рисовать прямо сейчас
  double get _effectiveZoom {
    if (_isPinching || _zoomCtrl.isAnimating) return _zoom;
    return _fitCover ? _maxZoom : 1.0;
  }

  @override
  void initState() {
    super.initState();

    _zoomCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
    )..addListener(() {
        if (_isPinching || !mounted) return;
        final t = Curves.easeOutCubic.transform(_zoomCtrl.value);
        setState(() => _zoom = _zoomTween.transform(t));
      });

    _initVideo();
  }

  @override
  void didUpdateWidget(VideoPlayerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);

    // Другой пост или автор сменил формат: возвращаемся к формату автора
    if (oldWidget.videoUrl != widget.videoUrl || oldWidget.fit != widget.fit) {
      _zoomCtrl.stop();
      _isPinching = false;
      _zoom = 1.0;
      _fitCover = widget.fit == BoxFit.cover;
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
      _controller!.seekTo(Duration.zero);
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
        unawaited(controller.play());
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
  // 🔥 Жесты щипка (двумя пальцами)
  // ============================================================
  void _animateZoomTo(double target) {
    _zoomTween = Tween<double>(begin: _zoom, end: target);
    _zoomCtrl.forward(from: 0);
  }

  void _onPinchStart(ScaleStartDetails details) {
    if (!_isInitialized) return;
    // Сначала запоминаем, где видео сейчас, и только потом останавливаем анимацию
    _zoom = _effectiveZoom;
    _zoomCtrl.stop();
    _zoomAtStart = _zoom;
    _isPinching = true;
  }

  void _onPinchUpdate(ScaleUpdateDetails details) {
    // Один палец не трогаем
    if (!_isPinching || details.pointerCount < 2) return;

    final double maxZoom = math.max(1.0, _maxZoom);
    final double next =
        (_zoomAtStart * details.scale).clamp(1.0, maxZoom).toDouble();

    if (next != _zoom) {
      setState(() => _zoom = next);
    }
  }

  void _onPinchEnd(ScaleEndDetails details) {
    // Остался хотя бы один палец: ждём, пока отпустят все
    if (details.pointerCount > 0) return;
    if (!_isPinching) return;
    _isPinching = false;

    final double span = _maxZoom - 1.0;
    final double progress = span <= 0.001 ? 0.0 : (_zoom - 1.0) / span;
    final bool toCover = progress >= 0.5;

    if (toCover != _fitCover) {
      HapticFeedback.selectionClick();
    }

    _animateZoomTo(toCover ? _maxZoom : 1.0);
    setState(() => _fitCover = toCover);
  }

  @override
  void dispose() {
    print('🗑️ [VIDEO] Disposing widget state');
    _zoomCtrl.dispose();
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
            // 1. Превью / Обложка (пока видео не готово), из кэша
            if (widget.thumbnailUrl != null && !_isInitialized)
              CachedNetworkImage(
                imageUrl: widget.thumbnailUrl!,
                fit: _fitCover ? BoxFit.cover : BoxFit.contain,
                fadeInDuration: Duration.zero,
                fadeOutDuration: Duration.zero,
                errorWidget: (_, __, ___) => const SizedBox.shrink(),
              ),

            // 2. Видеоплеер с защитой от переворота размеров
            if (_isInitialized && _controller != null)
              Positioned.fill(
                child: ClipRect(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final videoSize = _controller!.value.size;
                      final videoAspectRatio = _controller!.value.aspectRatio;

                      var width = videoSize.width;
                      var height = videoSize.height;

                      // Если видео по метаданным альбомное (aspectRatio > 1),
                      // но контейнер вертикальный (высота > ширина), меняем размеры местами,
                      // чтобы исключить горизонтальное сплющивание.
                      final bool isContainerPortrait =
                          constraints.maxHeight > constraints.maxWidth;
                      final bool isVideoReportedLandscape = videoAspectRatio > 1;

                      if (isVideoReportedLandscape && isContainerPortrait) {
                        width = videoSize.height;
                        height = videoSize.width;
                      }

                      // Во сколько раз нужно увеличить вписанное видео (Auto),
                      // чтобы оно заполнило экран (Full)
                      if (width > 0 && height > 0) {
                        final double sContain = math.min(
                          constraints.maxWidth / width,
                          constraints.maxHeight / height,
                        );
                        final double sCover = math.max(
                          constraints.maxWidth / width,
                          constraints.maxHeight / height,
                        );
                        _maxZoom =
                            sContain > 0 ? math.max(1.0, sCover / sContain) : 1.0;
                      } else {
                        _maxZoom = 1.0;
                      }

                      final double zoom = _effectiveZoom
                          .clamp(1.0, math.max(1.0, _maxZoom))
                          .toDouble();

                      return Transform.scale(
                        scale: zoom,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            // Обложка под видео (чтобы не мигало), масштабируется вместе с ним
                            if (widget.thumbnailUrl != null)
                              CachedNetworkImage(
                                imageUrl: widget.thumbnailUrl!,
                                fit: BoxFit.contain,
                                fadeInDuration: Duration.zero,
                                fadeOutDuration: Duration.zero,
                                errorWidget: (_, __, ___) =>
                                    const SizedBox.shrink(),
                              ),
                            FittedBox(
                              fit: BoxFit.contain,
                              child: SizedBox(
                                width: width,
                                height: height,
                                child: VideoPlayer(_controller!),
                              ),
                            ),
                          ],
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
