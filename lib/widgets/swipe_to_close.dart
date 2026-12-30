// lib/widgets/swipe_to_close.dart

import 'package:flutter/material.dart';

/// Два способа закрыть пост:
/// 1. Обычный свайп вправо.
/// 2. Зажал, потянул вниз-вправо, отпустил. Этот жест ловит PostItem
///    и вызывает start / update / end.
class SwipeToClose extends StatefulWidget {
  final Widget child;
  const SwipeToClose({super.key, required this.child});

  @override
  State<SwipeToClose> createState() => SwipeToCloseState();
}

class SwipeToCloseState extends State<SwipeToClose>
    with SingleTickerProviderStateMixin {
  /// true, пока палец держит пост: в это время иконки спрятаны
  final ValueNotifier<bool> held = ValueNotifier(false);

  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(_tick);

  Offset _offset = Offset.zero;
  Offset _from = Offset.zero;
  Offset _to = Offset.zero;
  bool _moved = false;
  bool _closing = false;
  bool _flat = false; // true = обычный свайп вправо, без уменьшения

  void _tick() {
    setState(() {
      _offset = Offset.lerp(_from, _to, Curves.easeOut.transform(_anim.value))!;
    });
  }

  @override
  void dispose() {
    _anim.dispose();
    held.dispose();
    super.dispose();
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
    if (fromStart.distance > 12) _moved = true;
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

  // ---------- обычный свайп вправо ----------
  void _swipeStart(DragStartDetails d) {
    if (_closing || held.value) return;
    _anim.stop();
    _flat = true;
  }

  void _swipeUpdate(DragUpdateDetails d) {
    if (_closing || held.value) return;
    final dx = _offset.dx + d.primaryDelta!;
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
    _from = _offset;
    _to = Offset.zero;
    _anim.forward(from: 0);
  }

  Future<void> _close() async {
    _closing = true;
    _from = _offset;
    _to = _flat
        ? Offset(MediaQuery.of(context).size.width, 0)
        : _offset + const Offset(80, 160);
    await _anim.forward(from: 0);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final p = (_offset.distance / 300).clamp(0.0, 1.0);
    final shrink = _flat ? 0.0 : p;
    final dim = _flat
        ? 0.5 * (1 - (_offset.dx / width).clamp(0.0, 1.0))
        : 1 - p;

    return Listener(
      // звонок, шторка и т.п.: возвращаем пост на место
      onPointerCancel: (_) {
        if (held.value) _release();
      },
      child: ColoredBox(
        color: Colors.black.withOpacity(dim),
        child: Opacity(
          opacity: _closing && !_flat ? 1 - _anim.value : 1,
          child: Transform.translate(
            offset: _offset,
            child: Transform.scale(
              scale: 1 - 0.35 * shrink,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(32 * shrink),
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
                            onPressed: () => Navigator.of(context).pop(),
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
    );
  }
}