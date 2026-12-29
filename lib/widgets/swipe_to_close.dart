import 'package:flutter/material.dart';

class SwipeToClose extends StatefulWidget {
  final Widget child;
  const SwipeToClose({super.key, required this.child});

  @override
  State<SwipeToClose> createState() => _SwipeToCloseState();
}

class _SwipeToCloseState extends State<SwipeToClose>
    with SingleTickerProviderStateMixin {
  // 0 = пост на месте, 1 = полностью уехал вправо
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  bool _closing = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _update(DragUpdateDetails d) {
    if (_closing) return;
    _c.value += d.primaryDelta! / MediaQuery.of(context).size.width;
  }

  Future<void> _end(DragEndDetails d) async {
    if (_closing) return;
    final v = d.primaryVelocity ?? 0;

    if (v > 700 || (_c.value > 0.35 && v > -300)) {
      _closing = true;
      await _c.animateTo(1, curve: Curves.easeOut);
      if (mounted) Navigator.of(context).pop();
    } else {
      _c.animateBack(0, curve: Curves.easeOut);
    }
  }

  void _cancel() {
    if (!_closing) _c.animateBack(0);
  }

  Widget _drag({Widget? child}) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: _update,
        onHorizontalDragEnd: _end,
        onHorizontalDragCancel: _cancel,
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;

    return AnimatedBuilder(
      animation: _c,
      child: Stack(
        children: [
          _drag(child: widget.child),
          // полоска у левого края: работает даже поверх карусели фото
          Positioned(left: 0, top: 0, bottom: 0, width: 24, child: _drag()),
          // стрелка назад
          Positioned(
            left: 4,
            top: MediaQuery.of(context).padding.top + 4,
            child: Material(
              color: Colors.transparent,
              child: IconButton(
                icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
          ),
        ],
      ),
      builder: (context, child) => ColoredBox(
        // затемнение экрана под постом
        color: Colors.black.withOpacity(0.5 * (1 - _c.value)),
        child: Transform.translate(
          offset: Offset(_c.value * width, 0),
          child: child,
        ),
      ),
    );
  }
}