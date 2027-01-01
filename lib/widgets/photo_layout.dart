// lib/widgets/photo_layout.dart
//
// Размер фото, который выбирает автор, и виджет, который его показывает.
// Формат строки в post['fitModes'] тот же, что и у видео:
//   'contain'                 → Auto
//   'cover'                   → Full по центру
//   'zoom:уровень:panX:panY'  → промежуточный размер и/или сдвиг кадра

import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

class PhotoLayout {
  /// 0.0 = Auto (фото целиком), 1.0 = Full (на весь экран)
  final double level;

  /// Сдвиг кадра от -1 до 1 (доля от допустимого)
  final double panX;
  final double panY;

  const PhotoLayout([this.level = 0.0, this.panX = 0.0, this.panY = 0.0]);

  static const List<double> levels = [0.0, 0.25, 0.5, 0.75, 1.0];

  bool get isAuto => level <= 0.001;

  String get code {
    if (isAuto) return 'contain';
    if (level >= 0.999 && panX.abs() < 0.005 && panY.abs() < 0.005) {
      return 'cover';
    }
    return 'zoom:${level.toStringAsFixed(3)}:${panX.toStringAsFixed(3)}:${panY.toStringAsFixed(3)}';
  }

  static PhotoLayout parse(String? code) {
    if (code == 'cover') return const PhotoLayout(1.0);
    if (code != null && code.startsWith('zoom:')) {
      final parts = code.split(':');
      if (parts.length == 4) {
        final level = double.tryParse(parts[1]);
        final x = double.tryParse(parts[2]);
        final y = double.tryParse(parts[3]);
        if (level != null && x != null && y != null) {
          return PhotoLayout(
            level.clamp(0.0, 1.0).toDouble(),
            x.clamp(-1.0, 1.0).toDouble(),
            y.clamp(-1.0, 1.0).toDouble(),
          );
        }
      }
    }
    return const PhotoLayout();
  }
}

/// Показывает фото в выбранном размере.
/// Если передан [onChanged], размер и кадр можно менять пальцами.
class PhotoFrame extends StatefulWidget {
  const PhotoFrame({
    super.key,
    required this.image,
    required this.layout,
    this.onChanged,
    this.oneFingerPan = false,
    this.overlay,
  });

  final ImageProvider image;
  final PhotoLayout layout;
  final ValueChanged<PhotoLayout>? onChanged;

  /// true: увеличенное фото двигается одним пальцем (когда фото одно).
  /// false: только двумя, чтобы одним пальцем листать карусель.
  final bool oneFingerPan;

  /// Ссылки поверх фото
  final Widget? overlay;

  @override
  State<PhotoFrame> createState() => _PhotoFrameState();
}

class _PhotoFrameState extends State<PhotoFrame> {
  ImageStream? _stream;
  ImageStreamListener? _listener;
  double? _aspect; // ширина / высота фото

  // то, что рисуется во время жеста
  bool _inGesture = false;
  bool _didPinch = false;
  double _scale = 1.0;
  Offset _offset = Offset.zero;
  double _startScale = 1.0;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;

  // размеры с последней отрисовки
  Size _view = Size.zero;
  Size _photo = Size.zero;
  double _coverScale = 1.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(PhotoFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image) _resolve();
  }

  // узнаём пропорции фото
  void _resolve() {
    final stream = widget.image.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stop();
    _stream = stream;
    _listener = ImageStreamListener((info, _) {
      final aspect = info.image.width / info.image.height;
      if (mounted && aspect != _aspect) setState(() => _aspect = aspect);
    }, onError: (_, __) {});
    stream.addListener(_listener!);
  }

  void _stop() {
    if (_listener != null) _stream?.removeListener(_listener!);
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  double _maxX(double s) => math.max(0.0, (_photo.width * s - _view.width) / 2);
  double _maxY(double s) => math.max(0.0, (_photo.height * s - _view.height) / 2);

  double get _targetScale => 1.0 + widget.layout.level * (_coverScale - 1.0);

  Offset get _targetOffset => Offset(
        widget.layout.panX * _maxX(_targetScale),
        widget.layout.panY * _maxY(_targetScale),
      );

  void _onStart(ScaleStartDetails d) {
    if (_aspect == null) return;
    if (!_inGesture) {
      _didPinch = false;
      _scale = _targetScale;
      _offset = _targetOffset;
    }
    _inGesture = true;
    _startScale = _scale;
    _startOffset = _offset;
    _startFocal = d.localFocalPoint;
  }

  void _onUpdate(ScaleUpdateDetails d) {
    if (!_inGesture) return;
    if (d.pointerCount >= 2) _didPinch = true;

    final center = _view.center(Offset.zero);
    // не меньше Auto и не больше Full
    final scale = (_startScale * d.scale)
        .clamp(1.0, math.max(1.0, _coverScale))
        .toDouble();
    // точка фото под пальцами остаётся под пальцами
    final point = (_startFocal - center - _startOffset) / _startScale;
    final raw = d.localFocalPoint - center - point * scale;

    setState(() {
      _scale = scale;
      _offset = Offset(
        raw.dx.clamp(-_maxX(scale), _maxX(scale)).toDouble(),
        raw.dy.clamp(-_maxY(scale), _maxY(scale)).toDouble(),
      );
    });
  }

  void _onEnd(ScaleEndDetails d) {
    if (d.pointerCount > 0 || !_inGesture) return;

    var level = widget.layout.level;
    // после щипка выбираем ближайший из готовых размеров
    if (_didPinch && _coverScale > 1.01) {
      final raw = (_scale - 1.0) / (_coverScale - 1.0);
      level = PhotoLayout.levels
          .reduce((a, b) => (raw - a).abs() <= (raw - b).abs() ? a : b);
    }
    final mx = _maxX(_scale);
    final my = _maxY(_scale);
    final x = mx > 0 ? (_offset.dx / mx).clamp(-1.0, 1.0).toDouble() : widget.layout.panX;
    final y = my > 0 ? (_offset.dy / my).clamp(-1.0, 1.0).toDouble() : widget.layout.panY;

    if (level != widget.layout.level) HapticFeedback.selectionClick();
    setState(() => _inGesture = false);
    widget.onChanged?.call(PhotoLayout(level, x, y));
  }

  @override
  Widget build(BuildContext context) {
    final content = LayoutBuilder(
      builder: (context, constraints) {
        final view = constraints.biggest;
        final aspect = _aspect;
        if (aspect == null) return const ColoredBox(color: Colors.black);

        // Auto: фото вписано в рамку 9:16, как и раньше
        final boxW = math.min(view.width, view.height * 9 / 16);
        final boxH = boxW * 16 / 9;
        final double w;
        final double h;
        if (boxW / boxH > aspect) {
          h = boxH;
          w = boxH * aspect;
        } else {
          w = boxW;
          h = boxW / aspect;
        }

        _view = view;
        _photo = Size(w, h);
        _coverScale = math.max(view.width / w, view.height / h);

        final scale = _inGesture ? _scale : _targetScale;
        final offset = _inGesture ? _offset : _targetOffset;

        return ColoredBox(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRect(
                child: Center(
                  child: AnimatedContainer(
                    duration: _inGesture
                        ? Duration.zero
                        : const Duration(milliseconds: 260),
                    curve: Curves.easeOutCubic,
                    width: w,
                    height: h,
                    transformAlignment: Alignment.center,
                    transform: Matrix4.translationValues(offset.dx, offset.dy, 0.0)
                        .multiplied(Matrix4.diagonal3Values(scale, scale, 1.0)),
                    child: Image(
                      image: widget.image,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
              ),
              // в Auto ссылки лежат в рамке 9:16, иначе на всём экране
              if (widget.overlay != null)
                widget.layout.isAuto
                    ? Center(
                        child: SizedBox(
                          width: boxW,
                          height: boxH,
                          child: widget.overlay,
                        ),
                      )
                    : Positioned.fill(child: widget.overlay!),
            ],
          ),
        );
      },
    );

    if (widget.onChanged == null) return content;

    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        if (widget.oneFingerPan)
          ScaleGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<ScaleGestureRecognizer>(
            () => ScaleGestureRecognizer(),
            (r) => r
              ..onStart = _onStart
              ..onUpdate = _onUpdate
              ..onEnd = _onEnd,
          )
        else
          _TwoFingerRecognizer:
              GestureRecognizerFactoryWithHandlers<_TwoFingerRecognizer>(
            () => _TwoFingerRecognizer(),
            (r) => r
              ..onStart = _onStart
              ..onUpdate = _onUpdate
              ..onEnd = _onEnd,
          ),
      },
      child: content,
    );
  }
}

/// Забирает жест, как только на фото легли два пальца,
/// чтобы карусель не листалась во время щипка.
class _TwoFingerRecognizer extends ScaleGestureRecognizer {
  final Set<int> _pointers = <int>{};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _pointers.add(event.pointer);
    if (_pointers.length >= 2) resolve(GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointers.remove(event.pointer);
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pointers.clear();
    super.didStopTrackingLastPointer(pointer);
  }
}