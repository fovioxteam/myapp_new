// lib/widgets/avatar_preview.dart

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Увеличение аватарки как в Instagram:
/// аватарка плавно «уезжает» со своего места в центр экрана и растёт,
/// фон становится белым. Закрывается одним нажатием на экран,
/// аватарка при этом возвращается на своё место.
///
/// Использование:
///   final _avatarPreview = AvatarPreview();
///   final GlobalKey _avatarKey = GlobalKey();   // на виджет аватарки
///   onLongPress: () => _avatarPreview.show(context, url, _avatarKey)
class AvatarPreview {
  OverlayEntry? _entry;

  /// true, пока аватарка открыта (чтобы спрятать оригинал на странице)
  final ValueNotifier<bool> isShowing = ValueNotifier<bool>(false);

  bool get isOpen => _entry != null;

  void show(BuildContext context, String imageUrl, GlobalKey originKey) {
    if (_entry != null || imageUrl.isEmpty) return;

    final box = originKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;

    // Где аватарка находится на экране прямо сейчас
    final origin = box.localToGlobal(Offset.zero) & box.size;

    HapticFeedback.mediumImpact();
    isShowing.value = true;

    _entry = OverlayEntry(
      builder: (_) => _AvatarPreviewOverlay(
        imageUrl: imageUrl,
        origin: origin,
        onClosed: hide,
      ),
    );
    // rootOverlay: true, чтобы перекрыть и нижнюю панель навигации
    Overlay.of(context, rootOverlay: true).insert(_entry!);
  }

  /// Мгновенно убирает оверлей (без анимации)
  void hide() {
    _entry?.remove();
    _entry = null;
    isShowing.value = false;
  }

  void dispose() {
    hide();
    isShowing.dispose();
  }
}

class _AvatarPreviewOverlay extends StatefulWidget {
  final String imageUrl;
  final Rect origin;
  final VoidCallback onClosed;

  const _AvatarPreviewOverlay({
    required this.imageUrl,
    required this.origin,
    required this.onClosed,
  });

  @override
  State<_AvatarPreviewOverlay> createState() => _AvatarPreviewOverlayState();
}

class _AvatarPreviewOverlayState extends State<_AvatarPreviewOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    reverseDuration: const Duration(milliseconds: 240),
  )..forward();

  late final Animation<double> _t = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );

  bool _closing = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _close() async {
    if (_closing) return;
    _closing = true;
    await _controller.reverse(); // аватарка возвращается на место
    if (mounted) widget.onClosed();
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.of(context).size;
    final diameter = (screen.shortestSide * 0.8).clamp(220.0, 380.0);

    // Конечное положение: по центру экрана
    final target = Rect.fromCenter(
      center: Offset(screen.width / 2, screen.height / 2),
      width: diameter,
      height: diameter,
    );

    return AnimatedBuilder(
      animation: _t,
      builder: (context, _) {
        final v = _t.value.clamp(0.0, 1.0);
        final rect = Rect.lerp(widget.origin, target, _t.value)!;

        return Material(
          type: MaterialType.transparency,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _close, // одно нажатие в любом месте закрывает
            child: Stack(
              children: [
                // Белый фон
                Positioned.fill(
                  child: ColoredBox(
                    color: Color.fromRGBO(255, 255, 255, 0.97 * v),
                  ),
                ),
                // Аватарка, летящая в центр
                Positioned.fromRect(
                  rect: rect,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Color.fromRGBO(0, 0, 0, 0.18 * v),
                          blurRadius: 24,
                          spreadRadius: 1,
                        ),
                      ],
                    ),
                    child: ClipOval(
                      child: CachedNetworkImage(
                        imageUrl: widget.imageUrl,
                        fit: BoxFit.cover,
                        fadeInDuration: Duration.zero,
                        fadeOutDuration: Duration.zero,
                        placeholder: (_, __) =>
                            Container(color: Colors.grey[200]),
                        errorWidget: (_, __, ___) => Container(
                          color: Colors.grey[200],
                          child: const Icon(Icons.person,
                              size: 96, color: Colors.grey),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}