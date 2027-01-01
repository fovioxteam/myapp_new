// lib/widgets/swipe_to_close.dart

import 'dart:math' as math;
import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';
import 'post_origin_registry.dart';

/// Два способа закрыть пост:
/// 1. Обычный свайп вправо.
/// 2. Зажал, потянул вниз-вправо, отпустил. Этот жест ловит PostItem
///    и вызывает start / update / end.
///
/// Если передан [currentPostId] и ячейка поста есть в сетке профиля
/// (обёрнута в PostOriginMarker), то пост при закрытии не гаснет, а
/// сжимается и «садится» на своё место в сетке. Пока пост тянут, эта
/// ячейка остаётся пустой.
class SwipeToClose extends StatefulWidget {
  final Widget child;

  /// Id поста, который сейчас на экране (вызывается в момент жеста).
  final String? Function()? currentPostId;

  const SwipeToClose({super.key, required this.child, this.currentPostId});

  @override
  State<SwipeToClose> createState() => SwipeToCloseState();
}

class SwipeToCloseState extends State<SwipeToClose>
    with SingleTickerProviderStateMixin {
  /// true, пока палец держит пост: в это время иконки спрятаны
  final ValueNotifier<bool> held = ValueNotifier(false);

  /// true, как только пост реально потянули (видео в этот момент на паузе)
  final ValueNotifier<bool> dragging = ValueNotifier(false);

  static const Duration _closeDuration = Duration(milliseconds: 150);
  static const Duration _releaseDuration = Duration(milliseconds: 200);
  static const double _cellRadius = 3.0;

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: _closeDuration,
  )..addListener(_tick);

  Offset _offset = Offset.zero;
  Offset _from = Offset.zero;
  Offset _to = Offset.zero;
  bool _moved = false;
  bool _closing = false;
  bool _flat = false; // true = обычный свайп вправо, без уменьшения

  // Посадка в ячейку сетки
  Rect? _originRect; // глобальные координаты ячейки
  double _scaleFrom = 1.0;
  double _scaleTo = 1.0;
  double _radiusFrom = 0.0;
  double _dimFrom = 1.0;
  String? _hiddenId;

  void _tick() {
    setState(() {
      _offset = Offset.lerp(
        _from,
        _to,
        Curves.easeOutCubic.transform(_anim.value),
      )!;
    });
  }

  @override
  void dispose() {
    _unhideOrigin();
    _anim.dispose();
    held.dispose();
    dragging.dispose();
    super.dispose();
  }

  // ---------- пустое место в сетке ----------
  void _hideOrigin() {
    final id = widget.currentPostId?.call();
    if (id == null || id.isEmpty) return;
    _hiddenId = id;
    PostOriginRegistry.hide(id);
  }

  void _unhideOrigin() {
    final id = _hiddenId;
    if (id != null) {
      PostOriginRegistry.unhide(id);
      _hiddenId = null;
    }
  }

  void start() {
    if (_closing) return;
    _anim.stop();
    _moved = false;
    _flat = false;
    held.value = true;
  }

  void update(Offset fromStart) {
    if (_closing || !held.value) return;
    if (fromStart.distance > 12 && !_moved) {
      _moved = true;
      dragging.value = true; // видео на паузу
      _hideOrigin(); // ячейка в сетке становится пустой
    }
    if (_moved) setState(() => _offset = fromStart);
  }

  /// Возвращает true, если пост подержали и отпустили без движения
  bool end(Velocity velocity) {
    if (_closing || !held.value) return false;
    if (!_moved) {
      _release();
      return true;
    }

    final v = velocity.pixelsPerSecond;
    final farEnough = _offset.distance > 110 && _offset.dx + _offset.dy > 0;
    final flick = v.dx + v.dy > 900;

    if (farEnough || flick) {
      _close();
    } else {
      _release();
    }
    return false;
  }

  /// Закрыть с анимацией (например, по стрелке «назад»)
  void closeAnimated() {
    if (_closing) return;
    _flat = false;
    dragging.value = true;
    _hideOrigin();
    _close();
  }

  // ---------- обычный свайп вправо ----------
  void _swipeStart(DragStartDetails d) {
    if (_closing || held.value) return;
    _anim.stop();
    _flat = true;
  }

  void _swipeUpdate(DragUpdateDetails d) {
    if (_closing || held.value) return;
    final dx = _offset.dx + d.primaryDelta!;
    if (dx > 6 && !dragging.value) dragging.value = true; // видео на паузу
    setState(() => _offset = Offset(dx < 0 ? 0 : dx, 0));
  }

  void _swipeEnd(DragEndDetails d) {
    if (_closing || held.value) return;
    final width = MediaQuery.of(context).size.width;
    final v = d.primaryVelocity ?? 0;

    if (v > 700 || (_offset.dx > width * 0.35 && v > -300)) {
      _close();
    } else {
      _release();
    }
  }

  Widget _swipeArea({Widget? child}) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragStart: _swipeStart,
        onHorizontalDragUpdate: _swipeUpdate,
        onHorizontalDragEnd: _swipeEnd,
        onHorizontalDragCancel: () {
          if (!held.value && _offset != Offset.zero) _release();
        },
        child: child,
      );

  void _release() {
    if (_closing) return;
    held.value = false;
    dragging.value = false; // видео снова играет
    _unhideOrigin();
    _from = _offset;
    _to = Offset.zero;
    _anim.duration = _releaseDuration;
    _anim.forward(from: 0);
  }

  Future<void> _close() async {
    _closing = true;
    final Size size = MediaQuery.of(context).size;
    _from = _offset;

    // Куда «садиться»: ячейка этого поста в сетке, если она видна на экране
    Rect? cell;
    if (!_flat) {
      final id = widget.currentPostId?.call();
      if (id != null && id.isNotEmpty) {
        cell = PostOriginRegistry.rectOf(id);
      }
    }

    if (_flat) {
      _to = Offset(size.width, 0);
    } else if (cell != null) {
      final double p = (_offset.distance / 300).clamp(0.0, 1.0);
      _originRect = cell;
      _scaleFrom = 1 - 0.35 * p;
      _radiusFrom = 32 * p;
      _dimFrom = 1 - p;
      // Пост масштабируется так, чтобы закрыть ячейку целиком, лишнее обрезается
      _scaleTo = math.max(cell.width / size.width, cell.height / size.height);
      _to = cell.center - Offset(size.width / 2, size.height / 2);
    } else {
      _to = _offset + const Offset(80, 160);
    }

    _anim.duration = _closeDuration;
    await _anim.forward(from: 0);
    if (!mounted) return;
    _unhideOrigin();
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final Size size = MediaQuery.of(context).size;
    final double width = size.width;
    final Rect? origin = _originRect;
    final bool landing = _closing && origin != null;
    final double t = Curves.easeOutCubic.transform(_anim.value);

    final double p = (_offset.distance / 300).clamp(0.0, 1.0);
    final double shrink = _flat ? 0.0 : p;

    double scale;
    double radius;
    double dim;
    Rect clipRect = Offset.zero & size;
    double clipRadius = 0.0;

    if (landing) {
      scale = lerpDouble(_scaleFrom, _scaleTo, t)!;
      radius = lerpDouble(_radiusFrom, 0.0, t)!;
      dim = lerpDouble(_dimFrom, 0.0, t)!;
      clipRect = Rect.lerp(Offset.zero & size, origin, t)!;
      clipRadius = _cellRadius * t;
    } else {
      scale = 1 - 0.35 * shrink;
      radius = 32 * shrink;
      dim = _flat
          ? 0.5 * (1 - (_offset.dx / width).clamp(0.0, 1.0))
          : 1 - p;
    }

    // Гаснуть пост больше не должен, если он садится в ячейку.
    // Запасной вариант (нет ячейки): короткое затухание.
    final double fade = (_closing && !_flat && !landing) ? 1 - _anim.value : 1.0;

    return Listener(
      // звонок, шторка и т.п.: возвращаем пост на место
      onPointerCancel: (_) {
        if (held.value) _release();
      },
      child: ColoredBox(
        color: Colors.black.withOpacity(dim.clamp(0.0, 1.0)),
        child: Opacity(
          opacity: fade.clamp(0.0, 1.0),
          child: ClipRRect(
            clipper: _RRectClipper(clipRect, clipRadius),
            clipBehavior: landing ? Clip.antiAlias : Clip.none,
            child: Transform.translate(
              offset: _offset,
              child: Transform.scale(
                scale: scale,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  child: Stack(
                    children: [
                      _swipeArea(child: widget.child),
                      // полоска у левого края: работает и поверх карусели фото
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        width: 24,
                        child: _swipeArea(),
                      ),
                      // стрелка назад
                      Positioned(
                        left: 4,
                        top: MediaQuery.of(context).padding.top + 4,
                        child: ValueListenableBuilder<bool>(
                          valueListenable: held,
                          builder: (context, isHeld, child) => Visibility(
                            visible: !isHeld,
                            child: child!,
                          ),
                          child: Material(
                            color: Colors.transparent,
                            child: IconButton(
                              icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white),
                              onPressed: closeAnimated,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Обрезка по прямоугольнику со скруглением: от всего экрана до ячейки сетки
class _RRectClipper extends CustomClipper<RRect> {
  final Rect rect;
  final double radius;

  const _RRectClipper(this.rect, this.radius);

  @override
  RRect getClip(Size size) => RRect.fromRectAndRadius(rect, Radius.circular(radius));

  @override
  bool shouldReclip(covariant _RRectClipper oldClipper) =>
      oldClipper.rect != rect || oldClipper.radius != radius;
}