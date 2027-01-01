// lib/widgets/post_origin_registry.dart

import 'package:flutter/material.dart';

/// Запоминает, где в сетке лежит ячейка каждого поста,
/// чтобы пост при закрытии мог «сесть» на своё место.
class PostOriginRegistry {
  static final Map<String, List<BuildContext>> _cells = {};

  /// Id постов, ячейки которых сейчас должны быть пустыми
  static final ValueNotifier<Set<String>> hidden = ValueNotifier(<String>{});

  static void hide(String id) {
    hidden.value = {...hidden.value, id};
  }

  static void unhide(String id) {
    // в микрозадаче: метод вызывают и из dispose, где обновлять экран нельзя
    Future.microtask(() {
      hidden.value = {...hidden.value}..remove(id);
    });
  }

  /// Положение ячейки на экране или null, если её не видно
  static Rect? rectOf(String id) {
    final list = _cells[id];
    if (list == null) return null;

    for (final context in list.reversed) {
      if (!context.mounted) continue;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;

      final rect = box.localToGlobal(Offset.zero) & box.size;
      final screen = Offset.zero & MediaQuery.of(context).size;
      if (rect.overlaps(screen)) return rect;
    }
    return null;
  }

  static void _add(String id, BuildContext context) {
    _cells.putIfAbsent(id, () => []).add(context);
  }

  static void _remove(String id, BuildContext context) {
    _cells[id]?.remove(context);
    if (_cells[id]?.isEmpty ?? false) _cells.remove(id);
  }
}

/// Обёртка для ячейки поста в сетке профиля
class PostOriginMarker extends StatefulWidget {
  final String postId;
  final Widget child;

  const PostOriginMarker({super.key, required this.postId, required this.child});

  @override
  State<PostOriginMarker> createState() => _PostOriginMarkerState();
}

class _PostOriginMarkerState extends State<PostOriginMarker> {
  @override
  void initState() {
    super.initState();
    PostOriginRegistry._add(widget.postId, context);
  }

  @override
  void didUpdateWidget(PostOriginMarker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.postId != widget.postId) {
      PostOriginRegistry._remove(oldWidget.postId, context);
      PostOriginRegistry._add(widget.postId, context);
    }
  }

  @override
  void dispose() {
    PostOriginRegistry._remove(widget.postId, context);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Set<String>>(
      valueListenable: PostOriginRegistry.hidden,
      child: widget.child,
      builder: (context, hidden, child) => Opacity(
        opacity: hidden.contains(widget.postId) ? 0 : 1,
        child: child,
      ),
    );
  }
}