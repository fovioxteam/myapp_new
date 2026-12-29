// lib/screens/avatar_crop_screen.dart

import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Экран выбора области аватарки.
/// Фото можно двигать и масштабировать под круглой рамкой.
/// Возвращает квадратный PNG-файл (File) через Navigator.pop,
/// либо null, если пользователь нажал Cancel.
class AvatarCropScreen extends StatefulWidget {
  final File imageFile;

  const AvatarCropScreen({super.key, required this.imageFile});

  @override
  State<AvatarCropScreen> createState() => _AvatarCropScreenState();
}

class _AvatarCropScreenState extends State<AvatarCropScreen> {
  ui.Image? _image;
  bool _saving = false;
  bool _failed = false;

  // Масштаб относительно «минимального» (когда фото ровно закрывает круг).
  // 1.0 = минимум, дальше приближать можно до _maxScale.
  double _scale = 1.0;
  Offset _offset = Offset.zero; // сдвиг фото от центра области
  Size _view = Size.zero;

  static const double _maxScale = 6.0;
  static const int _maxOutputSize = 720; // итоговый размер аватарки в пикселях

  // Состояние жеста
  double _startScale = 1.0;
  Offset _startOffset = Offset.zero;
  Offset _startFocal = Offset.zero;

  @override
  void initState() {
    super.initState();
    _loadImage();
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _loadImage() async {
    try {
      final bytes = await widget.imageFile.readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() => _image = frame.image);
    } catch (e) {
      print('❌ [AVATAR CROP] Failed to load image: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  // ---------- Геометрия ----------
  double get _diameter => math.max(100.0, math.min(_view.width, _view.height) - 48);

  /// Масштаб, при котором короткая сторона фото равна диаметру круга
  double get _baseScale => _diameter / math.min(_image!.width, _image!.height);

  /// Не даём сдвинуть фото так, чтобы внутри круга появилась пустота
  Offset _clampOffset(Offset o, double scale) {
    final double k = _baseScale * scale;
    final double maxX = math.max(0.0, (_image!.width * k - _diameter) / 2);
    final double maxY = math.max(0.0, (_image!.height * k - _diameter) / 2);
    return Offset(
      o.dx.clamp(-maxX, maxX).toDouble(),
      o.dy.clamp(-maxY, maxY).toDouble(),
    );
  }

  // ---------- Жесты ----------
  void _onScaleStart(ScaleStartDetails d) {
    if (_image == null) return;
    _startScale = _scale;
    _startOffset = _offset;
    _startFocal = d.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails d) {
    if (_image == null) return;

    final Offset center = Offset(_view.width / 2, _view.height / 2);
    final double newScale = (_startScale * d.scale).clamp(1.0, _maxScale).toDouble();

    // Точка фото под пальцами в начале жеста должна остаться под пальцами
    final Offset f0 = _startFocal - center;
    final Offset p = (f0 - _startOffset) / (_baseScale * _startScale);
    final Offset f1 = d.localFocalPoint - center;
    final Offset newOffset = _clampOffset(f1 - p * (_baseScale * newScale), newScale);

    setState(() {
      _scale = newScale;
      _offset = newOffset;
    });
  }

  // ---------- Обрезка ----------
  Future<void> _crop() async {
    if (_image == null || _saving) return;
    setState(() => _saving = true);

    try {
      final img = _image!;
      final double k = _baseScale * _scale;
      final Offset center = Offset(_view.width / 2, _view.height / 2);
      final Offset imgCenter = center + _offset;

      // Левый верхний угол фото на экране
      final double imgLeft = imgCenter.dx - img.width * k / 2;
      final double imgTop = imgCenter.dy - img.height * k / 2;

      // Квадрат вокруг круга на экране
      final double cropLeft = center.dx - _diameter / 2;
      final double cropTop = center.dy - _diameter / 2;

      // Переводим в координаты исходного фото
      final Rect src = Rect.fromLTWH(
        (cropLeft - imgLeft) / k,
        (cropTop - imgTop) / k,
        _diameter / k,
        _diameter / k,
      );

      final int out = math.max(256, math.min(_maxOutputSize, (_diameter / k).round()));

      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        img,
        src,
        Rect.fromLTWH(0, 0, out.toDouble(), out.toDouble()),
        Paint()
          ..filterQuality = FilterQuality.high
          ..isAntiAlias = true,
      );
      final picture = recorder.endRecording();
      final ui.Image result = await picture.toImage(out, out);
      final ByteData? data = await result.toByteData(format: ui.ImageByteFormat.png);
      result.dispose();

      if (data == null) throw Exception('Failed to encode image');

      final dir = await Directory.systemTemp.createTemp('avatar_crop');
      final file = File('${dir.path}/avatar_${DateTime.now().millisecondsSinceEpoch}.png');
      await file.writeAsBytes(data.buffer.asUint8List(), flush: true);

      print('✅ [AVATAR CROP] Saved ${out}x$out -> ${file.path}');

      if (mounted) Navigator.pop(context, file);
    } catch (e) {
      print('❌ [AVATAR CROP] Crop failed: $e');
      if (mounted) {
        setState(() => _saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not crop the photo')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final double bottomInset = MediaQuery.viewPaddingOf(context).bottom;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      // Тёмные значки статус-бара на белом фоне
      value: SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.dark,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Scaffold(
        backgroundColor: Colors.white,
        body: SafeArea(
          bottom: false,
          child: Column(
            children: [
              // Заголовок
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  'Move and Scale',
                  style: TextStyle(
                    color: Colors.black,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),

              // Область обрезки
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final newView = Size(constraints.maxWidth, constraints.maxHeight);
                    if (newView != _view) {
                      _view = newView;
                      // при смене размера области возвращаем фото в центр
                      if (_image != null) {
                        _offset = _clampOffset(_offset, _scale);
                      }
                    }

                    if (_failed) {
                      return const Center(
                        child: Text(
                          'Could not open the photo',
                          style: TextStyle(color: Colors.black54),
                        ),
                      );
                    }
                    if (_image == null) {
                      return const Center(
                        child: CircularProgressIndicator(color: Colors.black),
                      );
                    }

                    // ClipRect: увеличенное фото не заезжает на заголовок и кнопки
                    return ClipRect(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onScaleStart: _onScaleStart,
                        onScaleUpdate: _onScaleUpdate,
                        child: CustomPaint(
                          size: Size.infinite,
                          painter: _CropPainter(
                            image: _image!,
                            offset: _offset,
                            scale: _baseScale * _scale,
                            diameter: _diameter,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),

              // Кнопки
              Padding(
                padding: EdgeInsets.fromLTRB(24, 12, 24, 16 + bottomInset),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _saving ? null : () => Navigator.pop(context),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                        child: Text(
                          'Cancel',
                          style: TextStyle(
                            color: Colors.black,
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: (_image == null || _saving) ? null : _crop,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                        child: _saving
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.black,
                                ),
                              )
                            : Text(
                                'Done',
                                style: TextStyle(
                                  color: _image == null ? Colors.black38 : Colors.black,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CropPainter extends CustomPainter {
  final ui.Image image;
  final Offset offset;
  final double scale; // полный масштаб фото на экране
  final double diameter;

  _CropPainter({
    required this.image,
    required this.offset,
    required this.scale,
    required this.diameter,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final Offset center = Offset(size.width / 2, size.height / 2);

    // Фото
    final Rect dst = Rect.fromCenter(
      center: center + offset,
      width: image.width * scale,
      height: image.height * scale,
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      dst,
      Paint()..filterQuality = FilterQuality.high,
    );

    // Белая вуаль с круглым «окном»
    final Path overlay = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addOval(Rect.fromCircle(center: center, radius: diameter / 2));
    canvas.drawPath(overlay, Paint()..color = Colors.white.withOpacity(0.8));

    // Тонкая серая рамка круга (белую на белом не было бы видно)
    canvas.drawCircle(
      center,
      diameter / 2,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = Colors.black.withOpacity(0.15),
    );
  }

  @override
  bool shouldRepaint(covariant _CropPainter old) =>
      old.image != image ||
      old.offset != offset ||
      old.scale != scale ||
      old.diameter != diameter;
}