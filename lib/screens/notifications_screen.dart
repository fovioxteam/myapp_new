// lib/screens/notifications_screen.dart

import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:get/get.dart';
import 'user_profile_screen.dart';
import 'post_detail_screen.dart';
import '../controllers/notifications_controller.dart';
import '../services/follow_service.dart';

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  late NotificationsController controller;
  final FollowService _followService = Get.find<FollowService>();

  // миниатюры постов: каждый пост запрашиваем только один раз
  static final Map<String, Future<String>> _thumbCache = {};
  // у кого уже проверили статус подписки
  final Set<String> _checkedFollows = {};
  // смахнутые уведомления убираем из списка сразу
  final Set<String> _hiddenIds = {};
  
  @override
  void initState() {
    super.initState();
    
    if (!Get.isRegistered<NotificationsController>()) {
      Get.put(NotificationsController(), permanent: true);
    }
    
    controller = Get.find<NotificationsController>();
  }
  
  @override
  void dispose() {
    super.dispose();
  }
  
  // 🔥 ИСПРАВЛЕННЫЙ МЕТОД _showClearMenu
  void _showClearMenu() {
    showDialog(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          backgroundColor: Colors.white,
          title: const Text(
            'Clear All Notifications',
            style: TextStyle(
              color: Colors.black,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          content: const Text(
            'Are you sure you want to clear all notifications? This action cannot be undone.',
            style: TextStyle(
              color: Colors.black87,
              fontSize: 14,
            ),
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text(
                'Cancel',
                style: TextStyle(
                  color: Colors.black,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            TextButton(
              onPressed: () async {
                Navigator.of(dialogContext).pop();
                await controller.clearAllNotifications();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    _buildStyledSnackBar('All notifications cleared'),
                  );
                }
              },
              child: const Text(
                'Clear All',
                style: TextStyle(
                  color: Colors.red,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
  
  SnackBar _buildStyledSnackBar(String message) {
    return SnackBar(
      content: Row(
        children: [
          Container(
            width: 4,
            height: 24,
            decoration: BoxDecoration(
              color: Colors.grey[400],
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            message,
            style: const TextStyle(
              color: Colors.black,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
      backgroundColor: Colors.white,
      elevation: 0,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: Colors.grey[200]!),
      ),
      duration: const Duration(seconds: 2),
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    );
  }
  
  DateTime _dateOf(Map<String, dynamic> notification) =>
      (notification['createdAt'] as Timestamp?)?.toDate() ?? DateTime.now();

  String _getTimeAgo(DateTime date) {
    final difference = DateTime.now().difference(date);

    if (difference.inDays >= 7) return '${difference.inDays ~/ 7}w';
    if (difference.inDays > 0) return '${difference.inDays}d';
    if (difference.inHours > 0) return '${difference.inHours}h';
    if (difference.inMinutes > 0) return '${difference.inMinutes}m';
    return 'now';
  }

  // Крупные разделы вместо отдельного заголовка на каждый день
  String _getSection(DateTime date) {
    final now = DateTime.now();
    final days = DateTime.utc(now.year, now.month, now.day)
        .difference(DateTime.utc(date.year, date.month, date.day))
        .inDays;

    if (days <= 0) return 'Today';
    if (days == 1) return 'Yesterday';
    if (days < 7) return 'Last 7 days';
    if (days < 30) return 'Last 30 days';
    return 'Earlier';
  }

  // Лайки одного поста в пределах раздела складываются в одну строку.
  // Комментарии, подписки и упоминания остаются по отдельности.
  List<List<Map<String, dynamic>>> _groupNotifications(
      List<Map<String, dynamic>> items) {
    final Map<String, List<Map<String, dynamic>>> groups = {};
    for (final n in items) {
      final postId = n['postId']?.toString() ?? '';
      final key = n['type'] == 'like' && postId.isNotEmpty
          ? 'like|$postId|${_getSection(_dateOf(n))}'
          : 'one|${n['id']}';
      groups.putIfAbsent(key, () => []).add(n);
    }
    // порядок сохраняется: группа стоит там, где её самый новый лайк
    return groups.values.toList();
  }

  String _getNotificationBody(Map<String, dynamic> notification) {
    final type = notification['type'] ?? '';
    final senderName = notification['senderName']?.toString() ?? 'Someone';
    final commentText = notification['commentText']?.toString() ?? '';
    
    switch (type) {
      case 'like':
        return 'liked your post';
      case 'comment':
        if (commentText.isNotEmpty) {
          return 'commented: "$commentText"';
        }
        return 'commented on your post';
      case 'follow':
        return 'started following you';
      case 'mention':
        if (commentText.isNotEmpty) {
          return 'mentioned you in a comment: "$commentText"';
        }
        return 'mentioned you';
      default:
        return notification['body']?.toString() ?? '';
    }
  }
  
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        title: const Text(
          'Activity',
          style: TextStyle(
            color: Colors.black,
            fontWeight: FontWeight.w600,
            fontSize: 24,
          ),
        ),
        centerTitle: false,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: Colors.black),
          onPressed: () => Get.back(),
          splashRadius: 24,
          constraints: const BoxConstraints(),
        ),
        actions: [
          GetBuilder<NotificationsController>(
            builder: (ctrl) {
              if (ctrl.notifications.isNotEmpty) {
                return IconButton(
                  icon: const Icon(CupertinoIcons.delete, color: Colors.black, size: 22),
                  onPressed: _showClearMenu,
                  tooltip: 'Clear notifications',
                  splashRadius: 24,
                  constraints: const BoxConstraints(),
                );
              }
              return const SizedBox.shrink();
            },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: GetBuilder<NotificationsController>(
        builder: (ctrl) {
          if (ctrl.isLoading && ctrl.notifications.isEmpty) {
            return _buildShimmerLoading();
          }
          
          final source = ctrl.debouncedSearchQuery.isNotEmpty
              ? ctrl.filteredNotifications
              : ctrl.notifications;
          final visible = List<Map<String, dynamic>>.from(source)
              .where((n) => !_hiddenIds.contains(n['id']))
              .toList();

          if (visible.isEmpty) {
            return ctrl.debouncedSearchQuery.isNotEmpty
                ? _buildEmptySearchState()
                : _buildEmptyState();
          }

          final groups = _groupNotifications(visible);

          return CustomScrollView(
            controller: ctrl.scrollController,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: [
              CupertinoSliverRefreshControl(
                onRefresh: () async {
                  await ctrl.refreshNotifications();
                },
              ),
              SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    if (index == groups.length) {
                      if (ctrl.isLoadingMore) {
                        return const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(
                            child: CupertinoActivityIndicator(radius: 12),
                          ),
                        );
                      }
                      return const SizedBox(height: 24);
                    }

                    final group = groups[index];
                    final section = _getSection(_dateOf(group.first));
                    final showHeader = index == 0 ||
                        section != _getSection(_dateOf(groups[index - 1].first));

                    return Column(
                      children: [
                        if (showHeader) _buildSectionHeader(section),
                        _buildNotificationItem(group, ctrl),
                      ],
                    );
                  },
                  childCount: groups.length + 1,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
      alignment: Alignment.centerLeft,
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: Colors.black,
        ),
      ),
    );
  }

  Widget _buildShimmerLoading() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: 8,
      itemBuilder: (context, index) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: Colors.grey.shade200,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 150,
                      height: 14,
                      color: Colors.grey.shade200,
                    ),
                    const SizedBox(height: 6),
                    Container(
                      width: 100,
                      height: 12,
                      color: Colors.grey.shade200,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
  
  Widget _buildNotificationItem(
      List<Map<String, dynamic>> group, NotificationsController ctrl) {
    final notification = group.first;
    final type = notification['type']?.toString() ?? '';
    final isRead = group.every((n) => n['isRead'] == true);
    final ids = group.map((n) => n['id'].toString()).toList();

    // разные люди в группе (без повторов)
    final Map<String, Map<String, dynamic>> bySender = {};
    for (final n in group) {
      bySender.putIfAbsent(n['senderId']?.toString() ?? n['id'].toString(), () => n);
    }
    final senders = bySender.values.toList();

    return Dismissible(
      key: Key(ids.join(',')),
      dismissThresholds: const {
        DismissDirection.endToStart: 0.3,
      },
      background: Container(
        color: Colors.red,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        child: const Icon(Icons.delete_outline, color: Colors.white, size: 24),
      ),
      direction: DismissDirection.endToStart,
      confirmDismiss: (direction) async {
        return await showDialog(
          context: context,
          builder: (BuildContext dialogContext) {
            return AlertDialog(
              backgroundColor: Colors.white,
              title: const Text(
                'Delete Notification',
                style: TextStyle(
                  color: Colors.black,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              content: const Text(
                'Are you sure you want to delete this notification?',
                style: TextStyle(
                  color: Colors.black87,
                  fontSize: 14,
                ),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text(
                    'Cancel',
                    style: TextStyle(
                      color: Colors.black,
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text(
                    'Delete',
                    style: TextStyle(
                      color: Colors.red,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            );
          },
        );
      },
      onDismissed: (direction) {
        setState(() => _hiddenIds.addAll(ids));
        for (final id in ids) {
          ctrl.deleteNotification(id);
        }
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            _buildStyledSnackBar('Notification deleted'),
          );
        }
      },
      child: Material(
        color: isRead ? Colors.white : const Color(0xFFF5F5F7),
        child: InkWell(
          onTap: () => _handleNotificationTap(group, ctrl),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Row(
              children: [
                _buildAvatars(senders),
                const SizedBox(width: 12),
                Expanded(child: _buildText(senders, notification)),
                if (type == 'follow') ...[
                  const SizedBox(width: 12),
                  _buildFollowButton(notification['senderId']?.toString()),
                ] else if (notification['postId'] != null) ...[
                  const SizedBox(width: 12),
                  _buildThumbnail(notification['postId'].toString()),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAvatar(Map<String, dynamic> n, double radius) {
    final url = n['senderAvatar']?.toString() ?? '';
    return GestureDetector(
      onTap: () => _openProfile(n['senderId']),
      child: CircleAvatar(
        radius: radius,
        backgroundColor: Colors.grey.shade200,
        backgroundImage: url.isNotEmpty
            ? CachedNetworkImageProvider(url) as ImageProvider
            : null,
        child: url.isEmpty
            ? Icon(Icons.person, color: Colors.grey.shade400, size: radius)
            : null,
      ),
    );
  }

  // Один человек: обычная аватарка. Несколько: две внахлёст.
  Widget _buildAvatars(List<Map<String, dynamic>> senders) {
    return SizedBox(
      width: 46,
      height: 46,
      child: senders.length == 1
          ? _buildAvatar(senders.first, 23)
          : Stack(
              children: [
                Positioned(top: 0, right: 0, child: _buildAvatar(senders[1], 16)),
                Positioned(
                  bottom: 0,
                  left: 0,
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                    ),
                    child: _buildAvatar(senders.first, 16),
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildText(
      List<Map<String, dynamic>> senders, Map<String, dynamic> notification) {
    const bold = TextStyle(fontWeight: FontWeight.w700);
    String nameOf(Map<String, dynamic> n) =>
        n['senderName']?.toString() ?? 'User';

    return Text.rich(
      TextSpan(
        style: const TextStyle(color: Colors.black, fontSize: 14, height: 1.35),
        children: [
          TextSpan(text: nameOf(senders.first), style: bold),
          if (senders.length == 2) ...[
            const TextSpan(text: ' and '),
            TextSpan(text: nameOf(senders[1]), style: bold),
          ],
          if (senders.length > 2) ...[
            const TextSpan(text: ', '),
            TextSpan(text: nameOf(senders[1]), style: bold),
            const TextSpan(text: ' and '),
            TextSpan(
              text: senders.length == 3
                  ? '1 other'
                  : '${senders.length - 2} others',
              style: bold,
            ),
          ],
          TextSpan(text: ' ${_getNotificationBody(notification)}'),
          TextSpan(
            text: '  ${_getTimeAgo(_dateOf(notification))}',
            style: TextStyle(color: Colors.grey.shade500),
          ),
        ],
      ),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
    );
  }

  Future<String> _loadThumbnail(String postId) async {
    try {
      final doc = await FirebaseFirestore.instance
          .collection('posts')
          .doc(postId)
          .get();
      final data = doc.data();
      if (data == null) return '';
      final images = data['imageUrls'] as List?;
      for (final value in [
        data['thumbnailUrl'],
        if (images != null && images.isNotEmpty) images.first,
        data['imageUrl'],
        data['url'],
      ]) {
        final url = value?.toString() ?? '';
        if (url.isNotEmpty) return url;
      }
    } catch (e) {
      _thumbCache.remove(postId); // ошибка сети: попробуем ещё раз позже
    }
    return '';
  }

  Widget _buildThumbnail(String postId) {
    final placeholder = Container(color: Colors.grey.shade200);
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(
        width: 44,
        height: 44,
        child: FutureBuilder<String>(
          future: _thumbCache.putIfAbsent(postId, () => _loadThumbnail(postId)),
          builder: (context, snapshot) {
            final url = snapshot.data ?? '';
            if (url.isEmpty) return placeholder;
            return CachedNetworkImage(
              imageUrl: url,
              fit: BoxFit.cover,
              memCacheWidth: 150,
              placeholder: (_, __) => placeholder,
              errorWidget: (_, __, ___) => placeholder,
            );
          },
        ),
      ),
    );
  }

  Widget _buildFollowButton(String? userId) {
    if (userId == null || userId == FirebaseAuth.instance.currentUser?.uid) {
      return const SizedBox.shrink();
    }
    if (_checkedFollows.add(userId)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _followService.checkFollowStatus(userId);
      });
    }

    return Obx(() {
      final isFollowing = _followService.getCachedFollowStatus(userId);
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _followService.toggleFollow(userId),
        child: Container(
          width: 92,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: isFollowing ? const Color(0xFFEFEFF2) : Colors.black,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Text(
            isFollowing ? 'Following' : 'Follow',
            style: TextStyle(
              color: isFollowing ? Colors.black : Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      );
    });
  }

  void _openProfile(dynamic senderId) {
    if (senderId != null) {
      Get.to(() => UserProfileScreen(userId: senderId.toString()));
    }
  }

  void _handleNotificationTap(
      List<Map<String, dynamic>> group, NotificationsController ctrl) {
    // не ждём сервер, чтобы экран открывался сразу
    for (final n in group) {
      if (n['isRead'] != true) ctrl.markAsRead(n['id']);
    }

    final notification = group.first;
    switch (notification['type']) {
      case 'like':
      case 'comment':
      case 'mention':
        if (notification['postId'] != null) _openPostDetail(notification);
        break;
      case 'follow':
        _openProfile(notification['senderId']);
        break;
    }
  }

  Future<void> _openPostDetail(Map<String, dynamic> notification) async {
    final postId = notification['postId']?.toString();
    if (postId == null) return;
    
    try {
      final postDoc = await FirebaseFirestore.instance
          .collection('posts')
          .doc(postId)
          .get();
      
      if (postDoc.exists) {
        final post = postDoc.data()!;
        post['id'] = postDoc.id;
        
        Get.to(() => PostDetailScreen(
          posts: [post],
          initialIndex: 0,
          likedPosts: {},
          savedPosts: {},
          followingUsers: const [],
        ));
      } else {
        Get.snackbar(
          'Post not found',
          'This post may have been deleted',
          backgroundColor: Colors.black,
          colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM,
          duration: const Duration(seconds: 2),
        );
      }
    } catch (e) {
      print('Error opening post: $e');
    }
  }
  
  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.notifications_none,
                size: 48,
                color: Colors.grey.shade400,
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              'No Activity Yet',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: Colors.black87,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'When someone likes, comments or follows you,\nit will show up here.',
              style: TextStyle(
                fontSize: 14,
                color: Colors.grey.shade500,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
  
  Widget _buildEmptySearchState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              Icons.search_off,
              size: 64,
              color: Colors.grey.shade400,
            ),
            const SizedBox(height: 20),
            const Text(
              'No notifications found',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: Colors.black87,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Try a different search term',
              style: TextStyle(
                fontSize: 14,
                color: Colors.grey.shade500,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}