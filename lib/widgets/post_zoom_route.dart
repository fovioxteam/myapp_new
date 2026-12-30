// lib/widgets/post_zoom_route.dart
//
// Открытие и закрытие поста как в TikTok:
// пост вырастает из миниатюры. Свайпом вправо его можно схватить
// в любой точке и таскать пальцем, а отпустить: улетит в свою плитку.

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';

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
  Duration get transitionDuration => const Duration(milliseconds: 180);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 190);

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
  // точка, за которую схватили пост
  Offset _anchor = Offset.zero;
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

  // открыт ли первый снимок: тогда свайп вправо закрывает пост
  bool _atFirstPhoto = true;

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis == Axis.horizontal) {
      _atFirstPhoto = n.metrics.pixels <= n.metrics.minScrollExtent + 1;
    } else if (n is ScrollEndNotification && n.depth == 0) {
      _atFirstPhoto = true; // перелистнули на другой пост
    }
    return false;
  }

  // от левого края закрываем всегда, иначе только с первого фото
  bool _canClose(Offset start) => start.dx < 24 || _atFirstPhoto;

  void _onStart(DragStartDetails details) {
    _back.stop();
    // если поймали пост во время возврата, продолжаем с того же места
    if (_drag == Offset.zero) _anchor = details.globalPosition;
  }

  void _onUpdate(DragUpdateDetails details) {
    setState(() => _drag += details.delta);
  }

  void _onEnd(DragEndDetails details) {
    final velocity = details.velocity.pixelsPerSecond.dx;
    final far = _drag.dx > 70; // отпустили правее: сворачиваем
    final fast = velocity > 300 && _drag.dx > 0;
    final returning = velocity < -300;

    if ((far && !returning) || fast) {
      Navigator.of(context).pop();
    } else {
      // вернули назад: пост разворачивается обратно
      _releaseBack();
    }
  }

  void _releaseBack() {
    _releasedFrom = _drag;
    _back.forward(from: 0);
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
        final t = (closing ? Curves.easeInCubic : Curves.easeOutQuart)
            .transform(widget.animation.value);

        // пока тянут пальцем: пост уменьшается вокруг точки захвата,
        // поэтому эта точка всё время остаётся под пальцем
        // размер зависит в основном от увода вбок, по высоте почти нет
        final progress = (_drag.dx.abs() / size.width +
                _drag.dy.abs() / size.height * 0.3)
            .clamp(0.0, 1.0);
        final scale = 1 - 0.5 * progress;
        final dragged = (_anchor * (1 - scale) + _drag) & (size * scale);

        final rect = Rect.lerp(origin, dragged, t)!;
        // у самой плитки плавно растворяемся
        final opacity = (t / 0.25).clamp(0.0, 1.0);
        // чем меньше пост, тем светлее профиль под ним
        final dim = (t * (0.6 - 0.5 * progress)).clamp(0.0, 1.0);

        return RawGestureDetector(
          behavior: HitTestBehavior.translucent,
          gestures: <Type, GestureRecognizerFactory>{
            _SwipeRightRecognizer:
                GestureRecognizerFactoryWithHandlers<_SwipeRightRecognizer>(
              () => _SwipeRightRecognizer(),
              (recognizer) => recognizer
                ..canClose = _canClose
                ..onStart = _onStart
                ..onUpdate = _onUpdate
                ..onEnd = _onEnd
                ..onCancel = _releaseBack,
            ),
          },
          child: Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(color: Colors.black.withOpacity(dim)),
            ),
            Positioned.fromRect(
              rect: rect,
              child: Opacity(
                opacity: opacity,
                child: ClipRect(
                  child: FittedBox(
                    fit: BoxFit.cover,
                    clipBehavior: Clip.hardEdge,
                    child: SizedBox(
                      width: size.width,
                      height: size.height,
                      child: NotificationListener<ScrollNotification>(
                        onNotification: _onScroll,
                        child: Stack(
                          children: [
                            Positioned.fill(child: page!),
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
          ),
        );
      },
    );
  }
}

/// Забирает свайп вправо раньше, чем его перехватит листалка фото,
/// а дальше позволяет таскать пост в любую сторону.
class _SwipeRightRecognizer extends PanGestureRecognizer {
  late bool Function(Offset start) canClose;
  Offset? _start;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _start = event.position;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    final start = _start;
    if (start != null && event is PointerMoveEvent) {
      final d = event.position - start;
      // порог меньше, чем у листалки фото (18), поэтому успеваем первыми
      if (d.dx > 10 && d.dx > d.dy.abs() * 1.5 && canClose(start)) {
        _start = null;
        resolve(GestureDisposition.accepted);
      } else if (d.distance > 18) {
        // влево или по вертикали: уступаем ленте и листалке фото
        _start = null;
        resolve(GestureDisposition.rejected);
        return;
      }
    }
    super.handleEvent(event);
  }
}