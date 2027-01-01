// lib/widgets/post_zoom_route.dart
//
// Открытие и закрытие поста как в TikTok:
// пост вырастает из миниатюры, а на её месте в сетке остаётся пустая ячейка.
// Свайпом вправо пост можно схватить и таскать пальцем, а отпустить:
// пост сразу выключается, и обложка мгновенно встаёт в свою ячейку.

import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:cached_network_image/cached_network_image.dart';

import 'post_origin_registry.dart';

/// Где на экране находится нажатая миниатюра и какие посты в сетке.
class PostZoom {
  /// true, пока пост тянут пальцем: видео слушает это и встаёт на паузу
  static final ValueNotifier<bool> dragging = ValueNotifier(false);

  static Rect? _origin;
  static List<String> _ids = const [];
  static List<String> _thumbnails = const [];
  static int _index = 0;

  /// Вызывать в onTap плитки, с context самой плитки.
  static void rememberTile(
    BuildContext context, {
    List<String> ids = const [],
    List<String> thumbnails = const [],
    int index = 0,
  }) {
    final box = context.findRenderObject();
    if (box is RenderBox && box.hasSize) {
      _origin = box.localToGlobal(Offset.zero) & box.size;
    }
    _ids = ids;
    _thumbnails = thumbnails;
    _index = index;
  }

  static void _clear() {
    _origin = null;
    _ids = const [];
    _thumbnails = const [];
    _index = 0;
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
  PostZoomRoute({required this.builder})
      : origin = PostZoom._origin,
        postIds = PostZoom._ids,
        thumbnails = PostZoom._thumbnails,
        _index = PostZoom._index {
    PostZoom._clear();
  }

  final WidgetBuilder builder;
  final Rect? origin;
  final List<String> postIds;
  final List<String> thumbnails;

  /// Номер поста, который сейчас на экране
  int _index;

  String? get _currentId =>
      _index >= 0 && _index < postIds.length ? postIds[_index] : null;

  String get _currentThumbnail =>
      _index >= 0 && _index < thumbnails.length ? thumbnails[_index] : '';

  /// true, пока ячейка текущего поста пустая
  bool _cellHidden = false;

  /// Пролистали на другой пост: пустой становится уже его ячейка
  void _showPost(int index) {
    if (index == _index || index < 0 || index >= postIds.length) return;
    final old = _currentId;
    _index = index;
    if (!_cellHidden) return;
    PostOriginRegistry.hide(postIds[index]);
    if (old != null) PostOriginRegistry.unhide(old);
  }

  // Ячейка пустеет и возвращается, только пока пост ещё накрывает её собой,
  // поэтому самого переключения не видно (нет моргания)
  void _syncCell() {
    final id = _currentId;
    if (id == null) return;
    final hide = controller!.value > 0.1;
    if (hide == _cellHidden) return;
    _cellHidden = hide;
    if (hide) {
      PostOriginRegistry.hide(id);
    } else {
      PostOriginRegistry.unhide(id);
    }
  }

  @override
  void install() {
    super.install();
    controller!.addListener(_syncCell);
  }

  // запасной случай: экран убрали без анимации
  @override
  void dispose() {
    final id = _currentId;
    if (_cellHidden && id != null) PostOriginRegistry.unhide(id);
    // в микрозадаче: из dispose обновлять экран нельзя
    Future.microtask(() => PostZoom.dragging.value = false);
    super.dispose();
  }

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
  Duration get transitionDuration => const Duration(milliseconds: 120);

  @override
  // без анимации закрытия: как в TikTok, обложка появляется сразу
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation) {
    return _PostZoomPage(
      route: this,
      animation: animation,
      child: _PostZoomScope(child: Builder(builder: builder)),
    );
  }
}

class _PostZoomPage extends StatefulWidget {
  const _PostZoomPage({
    required this.route,
    required this.animation,
    required this.child,
  });

  final PostZoomRoute<dynamic> route;
  final Animation<double> animation;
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

  // ячейка, в которую пост должен «сесть»
  late Rect? _target = widget.route.origin;

  // возврат на место, если свайп не доведён
  late final AnimationController _back = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 130),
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
    final metrics = n.metrics;
    if (metrics.axis == Axis.horizontal) {
      _atFirstPhoto = metrics.pixels <= metrics.minScrollExtent + 1;
    } else if (n is ScrollEndNotification) {
      if (n.depth == 0) _atFirstPhoto = true; // перелистнули на другой пост
      if (metrics is PageMetrics) {
        _onPost(metrics.page?.round() ?? 0);
      }
    }
    return false;
  }

  void _onPost(int index) {
    final route = widget.route;
    if (index == route._index || index >= route.postIds.length) return;
    route._showPost(index);
    // null, если ячейка сейчас за пределами экрана
    setState(() => _target = PostOriginRegistry.rectOf(route.postIds[index]));
  }

  // от левого края закрываем всегда, иначе только с первого фото
  bool _canClose(Offset start) => start.dx < 24 || _atFirstPhoto;

  void _onStart(DragStartDetails details) {
    _back.stop();
    PostZoom.dragging.value = true; // видео на паузу
    // если поймали пост во время возврата, продолжаем с того же места
    if (_drag == Offset.zero) _anchor = details.globalPosition;
  }

  void _onUpdate(DragUpdateDetails details) {
    setState(() => _drag += details.delta);
  }

  void _onEnd(DragEndDetails details) {
    final velocity = details.velocity.pixelsPerSecond.dx;
    final far = _drag.dx > 40; // отпустили правее: сворачиваем
    final fast = velocity > 200 && _drag.dx > 0;
    final returning = velocity < -300;

    if ((far && !returning) || fast) {
      Navigator.of(context).pop();
    } else {
      // вернули назад: пост разворачивается обратно
      _releaseBack();
    }
  }

  void _releaseBack() {
    PostZoom.dragging.value = false; // вернули пост: видео играет дальше
    _releasedFrom = _drag;
    _back.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final full = Offset.zero & size;

    final hasCell = _target != null;
    // если ячейка неизвестна, уменьшаемся в центр экрана
    final origin = _target ??
        Rect.fromCenter(
          center: full.center,
          width: size.width * 0.3,
          height: size.height * 0.3,
        );
    final thumbnail = widget.route._currentThumbnail;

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
        final scale = 1 - 0.65 * progress;
        final dragged = (_anchor * (1 - scale) + _drag) & (size * scale);

        final rect = Rect.lerp(origin, dragged, t)!;
        // пост не гаснет, а садится в ячейку; гаснет, только если ячейки нет
        final opacity = hasCell ? 1.0 : (t / 0.25).clamp(0.0, 1.0);
        // у самой ячейки пост плавно превращается в её картинку
        final thumbOpacity =
            hasCell && thumbnail.isNotEmpty ? (1 - t / 0.35).clamp(0.0, 1.0) : 0.0;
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
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        FittedBox(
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
                        if (thumbOpacity > 0)
                          IgnorePointer(
                            child: Opacity(
                              opacity: thumbOpacity,
                              child: CachedNetworkImage(
                                imageUrl: thumbnail,
                                fit: BoxFit.cover,
                                memCacheWidth: 400,
                                fadeInDuration: Duration.zero,
                                fadeOutDuration: Duration.zero,
                              ),
                            ),
                          ),
                      ],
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