// lib/widgets/post_zoom_route.dart
//
// Открытие и закрытие поста как в TikTok:
// пост вырастает из миниатюры, при свайпе вправо едет за пальцем,
// уменьшается и улетает обратно в свою плитку.

import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';

/// Где на экране находится нажатая миниатюра.
class PostZoom {
  static Rect? _origin;

  /// Вызывать в onTap плитки, с context самой плитки.
  static void rememberTile(BuildContext context) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      _origin = box.localToGlobal(Offset.zero) & box.size;
    }
  }

  /// true, если экран открыт этим переходом.
  static bool isInside(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_PostZoomScope>() != null;
}

class _PostZoomScope extends InheritedWidget {
  const _PostZoomScope({required super.child});

  @override
  bool updateShouldNotify(_PostZoomScope oldWidget) => false;
}

/// Используется вместо MaterialPageRoute.
class PostZoomRoute<T> extends PageRoute<T> {
  PostZoomRoute({required this.builder}) : origin = PostZoom._origin {
    PostZoom._origin = null;
  }

  final WidgetBuilder builder;
  final Rect? origin;

  // прозрачный маршрут: под постом виден профиль
  @override
  bool get opaque => false;

  @override
  bool get maintainState => true;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 280);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 260);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation) {
    return _PostZoomPage(
      animation: animation,
      origin: origin,
      child: _PostZoomScope(child: Builder(builder: builder)),
    );
  }
}

class _PostZoomPage extends StatefulWidget {
  const _PostZoomPage({
    required this.animation,
    required this.origin,
    required this.child,
  });

  final Animation<double> animation;
  final Rect? origin;
  final Widget child;

  @override
  State<_PostZoomPage> createState() => _PostZoomPageState();
}

class _PostZoomPageState extends State<_PostZoomPage>
    with SingleTickerProviderStateMixin {
  // насколько страницу оттянули пальцем
  Offset _drag = Offset.zero;
  Offset _releasedFrom = Offset.zero;

  // возврат на место, если свайп не доведён
  late final AnimationController _back = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(() {
      setState(() {
        _drag = Offset.lerp(_releasedFrom, Offset.zero,
            Curves.easeOutCubic.transform(_back.value))!;
      });
    });

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  void _onStart(DragStartDetails details) => _back.stop();

  void _onUpdate(DragUpdateDetails details) {
    setState(() => _drag += details.delta);
  }

  void _onEnd(DragEndDetails details) {
    final width = MediaQuery.of(context).size.width;
    final velocity = details.velocity.pixelsPerSecond.dx;
    final far = _drag.dx > width * 0.25;
    final fast = velocity > 700 && _drag.dx > 0;

    if ((far && velocity > -300) || fast) {
      Navigator.of(context).pop();
    } else {
      _releaseBack();
    }
  }

  void _releaseBack() {
    _releasedFrom = _drag;
    _back.forward(from: 0);
  }

  Widget _dragArea({Widget? child}) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: _onStart,
      onHorizontalDragUpdate: _onUpdate,
      onHorizontalDragEnd: _onEnd,
      onHorizontalDragCancel: _releaseBack,
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final full = Offset.zero & size;

    // если миниатюра неизвестна, вырастаем из центра экрана
    final origin = widget.origin ??
        Rect.fromCenter(
          center: full.center,
          width: size.width * 0.3,
          height: size.height * 0.3,
        );

    return AnimatedBuilder(
      animation: widget.animation,
      child: RepaintBoundary(child: widget.child),
      builder: (context, page) {
        // и открытие, и закрытие быстрые в начале и мягкие в конце
        final closing = widget.animation.status == AnimationStatus.reverse;
        final t = (closing ? Curves.easeInCubic : Curves.easeOutCubic)
            .transform(widget.animation.value);

        // пока тянут пальцем: страница чуть уменьшается и идёт за ним
        final dx = _drag.dx < 0 ? 0.0 : _drag.dx;
        final progress = (dx / size.width).clamp(0.0, 1.0);
        final scale = 1 - 0.3 * progress;
        final dragged = Rect.fromCenter(
          center: full.center + Offset(dx, dx > 0 ? _drag.dy * 0.5 : 0),
          width: size.width * scale,
          height: size.height * scale,
        );

        final rect = Rect.lerp(origin, dragged, t)!;
        final radius = lerpDouble(0, 14, (progress * 4).clamp(0.0, 1.0))!;
        // у самой плитки плавно растворяемся
        final opacity = (t / 0.25).clamp(0.0, 1.0);
        final dim = (t * (0.75 - 0.6 * progress)).clamp(0.0, 1.0);

        return Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(color: Colors.black.withOpacity(dim)),
            ),
            Positioned.fromRect(
              rect: rect,
              child: Opacity(
                opacity: opacity,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  child: FittedBox(
                    fit: BoxFit.cover,
                    clipBehavior: Clip.hardEdge,
                    child: SizedBox(
                      width: size.width,
                      height: size.height,
                      child: _dragArea(
                        child: Stack(
                          children: [
                            Positioned.fill(child: page!),

                            // свайп от левого края работает всегда,
                            // даже на посте с несколькими фото
                            Positioned(
                              left: 0,
                              top: 0,
                              bottom: 0,
                              width: 24,
                              child: _dragArea(),
                            ),

                            Positioned(
                              top: MediaQuery.of(context).padding.top + 4,
                              left: 4,
                              child: IconButton(
                                onPressed: () => Navigator.of(context).pop(),
                                icon: const Icon(
                                  CupertinoIcons.chevron_back,
                                  color: Colors.white,
                                  size: 28,
                                  shadows: [
                                    Shadow(color: Colors.black54, blurRadius: 6),
                                  ],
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
          ],
        );
      },
    );
  }
}