// lib/widgets/comments_bottom_sheet.dart

import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'empty_state.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:get/get.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../controllers/post_controller.dart';
import '../controllers/profile_controller.dart';
import '../screens/profile_screen.dart' as profile;
import '../screens/user_profile_screen.dart';

class CommentsBottomSheet extends StatefulWidget {
  final String photoId;
  final String postOwnerId;
  final String postImageUrl;

  /// Сообщает высоту шторки, чтобы пост мог подвинуться над ней
  final ValueChanged<double>? onHeightChanged;

  const CommentsBottomSheet({
    super.key,
    this.onHeightChanged,
    required this.photoId,
    required this.postOwnerId,
    required this.postImageUrl,
  });

  @override
  State<CommentsBottomSheet> createState() => _CommentsBottomSheetState();
}

class _CommentsBottomSheetState extends State<CommentsBottomSheet> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _isSending = false;

  final PostController _postController = Get.find<PostController>();
  final ProfileController _profileController = Get.find<ProfileController>();

  String? _replyingToUserId;
  String? _replyingToUsername;
  String? _replyingToCommentId;

  final Map<String, bool> _expandedReplies = {};

  // Контроллер прокрутки самого списка (его отдаёт DraggableScrollableSheet)
  ScrollController? _listController;

  static const int _pageSize = 20;

  // ⚡ Поток комментариев создаётся ОДИН раз.
  // Раньше он создавался заново на каждой перерисовке (каждая буква, открытие
  // клавиатуры), и Firestore каждый раз подписывался заново.
  late final Stream<QuerySnapshot> _commentsStream;

  // ============================================================
  // 🔥 КЭШ ДАННЫХ ПОЛЬЗОВАТЕЛЕЙ
  // Комментарии показываются сразу с именем и аватаркой, которые уже лежат
  // в самом комментарии. Свежие данные профилей докачиваются ОДНИМ пакетом
  // в фоне, а не отдельным запросом на каждый комментарий.
  // ============================================================
  final Map<String, Map<String, String>> _userCache = {};
  final Set<String> _requestedUsers = {};

  @override
  void initState() {
    super.initState();
    print('📱 [CommentsBottomSheet] INIT for post: ${widget.photoId}');

    _commentsStream = FirebaseFirestore.instance
        .collection('posts')
        .doc(widget.photoId)
        .collection('comments')
        .orderBy('createdAt', descending: true)
        .limit(_pageSize)
        .snapshots();
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _cancelReply() {
    setState(() {
      _replyingToUserId = null;
      _replyingToUsername = null;
      _replyingToCommentId = null;
    });
  }

  List<String> _extractMentions(String text) {
    final regex = RegExp(r'@(\w+)');
    final matches = regex.allMatches(text);
    return matches.map((match) => match.group(1)!).toList();
  }

  Future<String?> _getUserIdByUsername(String username) async {
    try {
      final userQuery = await FirebaseFirestore.instance
          .collection('users')
          .where('username', isEqualTo: username)
          .limit(1)
          .get();

      if (userQuery.docs.isNotEmpty) {
        return userQuery.docs.first.id;
      }
    } catch (e) {
      print('Error finding user by username: $e');
    }
    return null;
  }

  Future<void> _sendNotification({
    required String userId,
    required String type,
    required String senderId,
    required String senderName,
    required String senderAvatar,
    required String title,
    required String body,
    String? postId,
    String? commentId,
    String? commentText,
  }) async {
    if (userId == senderId) return;

    try {
      await FirebaseFirestore.instance.collection('notifications').add({
        'userId': userId,
        'type': type,
        'senderId': senderId,
        'senderName': senderName,
        'senderAvatar': senderAvatar,
        'title': title,
        'body': body,
        'postId': postId,
        'commentId': commentId,
        'commentText': commentText,
        'isRead': false,
        'createdAt': FieldValue.serverTimestamp(),
      });
      print('✅ Notification sent to: $userId (type: $type)');
    } catch (e) {
      print('❌ Error sending notification: $e');
    }
  }

  /// Уведомления отправляются в фоне, чтобы поле ввода очищалось сразу
  Future<void> _notifyAfterComment({
    required String text,
    required String commentId,
    required String username,
    required String userAvatar,
    required String currentUserId,
    required String? replyToUserId,
  }) async {
    if (widget.postOwnerId != currentUserId && replyToUserId == null) {
      await _sendNotification(
        userId: widget.postOwnerId,
        type: 'comment',
        senderId: currentUserId,
        senderName: username,
        senderAvatar: userAvatar,
        title: 'New Comment',
        body: 'commented on your post: "$text"',
        postId: widget.photoId,
        commentId: commentId,
        commentText: text,
      );
    }

    if (replyToUserId != null && replyToUserId != currentUserId) {
      await _sendNotification(
        userId: replyToUserId,
        type: 'comment',
        senderId: currentUserId,
        senderName: username,
        senderAvatar: userAvatar,
        title: 'New Reply',
        body: 'replied to your comment: "$text"',
        postId: widget.photoId,
        commentId: commentId,
        commentText: text,
      );
    }

    final mentions = _extractMentions(text);
    for (final mentionedUsername in mentions) {
      final mentionedUserId = await _getUserIdByUsername(mentionedUsername);
      if (mentionedUserId != null && mentionedUserId != currentUserId) {
        await _sendNotification(
          userId: mentionedUserId,
          type: 'mention',
          senderId: currentUserId,
          senderName: username,
          senderAvatar: userAvatar,
          title: 'Mention',
          body: 'mentioned you in a comment: "$text"',
          postId: widget.photoId,
          commentId: commentId,
          commentText: text,
        );
      }
    }
  }

  Future<void> _addComment() async {
    final text = _controller.text.trim();

    if (text.isEmpty || _isSending) return;

    final currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser == null) return;

    setState(() => _isSending = true);

    print('\n📝📝📝 [CommentsBottomSheet] ========== ADDING COMMENT ==========');
    print('📝 Post ID: ${widget.photoId}');
    print('📝 Comment text: "$text"');

    // Запоминаем, кому отвечаем (дальше мы сразу сбросим ответ в интерфейсе)
    final replyToUserId = _replyingToUserId;
    final replyToUsername = _replyingToUsername;
    final replyToCommentId = _replyingToCommentId;

    try {
      final userDoc = await FirebaseFirestore.instance
          .collection('users')
          .doc(currentUser.uid)
          .get();

      final userData = userDoc.data() ?? {};
      final username = userData['username'] ?? currentUser.displayName ?? 'User';
      final userAvatar = userData['avatarUrl'] ?? currentUser.photoURL ?? '';

      final Map<String, dynamic> commentData = {
        'text': text,
        'userId': currentUser.uid,
        'username': username,
        'userAvatar': userAvatar,
        'createdAt': FieldValue.serverTimestamp(),
        'likes': 0,
        'likedBy': [],
      };

      if (replyToUserId != null) {
        commentData['replyToUserId'] = replyToUserId;
        commentData['replyToUsername'] = replyToUsername;
        commentData['replyToCommentId'] = replyToCommentId;
        commentData['parentId'] = replyToCommentId;
      }

      final docRef = await FirebaseFirestore.instance
          .collection('posts')
          .doc(widget.photoId)
          .collection('comments')
          .add(commentData);

      final commentId = docRef.id;

      await FirebaseFirestore.instance
          .collection('posts')
          .doc(widget.photoId)
          .update({
        'comments': FieldValue.increment(1),
      });

      _postController.incrementComments(widget.photoId);

      print('✅ Comment added and counter incremented in PostController');

      // ⚡ Поле очищаем сразу, уведомления уходят в фоне
      _controller.clear();
      _cancelReply();

      unawaited(_notifyAfterComment(
        text: text,
        commentId: commentId,
        username: username.toString(),
        userAvatar: userAvatar.toString(),
        currentUserId: currentUser.uid,
        replyToUserId: replyToUserId,
      ));

      print('📝📝📝 ========== COMMENT ADDED SUCCESSFULLY ==========\n');

      Future.delayed(const Duration(milliseconds: 300), () {
        final lc = _listController;
        if (mounted && lc != null && lc.hasClients) {
          lc.animateTo(
            0,
            duration: const Duration(milliseconds: 500),
            curve: Curves.easeOut,
          );
        }
      });
    } catch (e) {
      print('❌❌❌ [CommentsBottomSheet] ERROR adding comment: $e');
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _toggleLike(String commentId, List<String> likedBy, int currentLikes) async {
    final currentUser = FirebaseAuth.instance.currentUser;
    if (currentUser == null) return;

    try {
      final commentRef = FirebaseFirestore.instance
          .collection('posts')
          .doc(widget.photoId)
          .collection('comments')
          .doc(commentId);

      if (likedBy.contains(currentUser.uid)) {
        likedBy.remove(currentUser.uid);
        await commentRef.update({
          'likedBy': likedBy,
          'likes': currentLikes - 1,
        });
      } else {
        likedBy.add(currentUser.uid);
        await commentRef.update({
          'likedBy': likedBy,
          'likes': currentLikes + 1,
        });
      }
    } catch (e) {
      print('❌ Error toggling like: $e');
    }
  }

  void _setReply(String userId, String username, String commentId) {
    setState(() {
      _replyingToUserId = userId;
      _replyingToUsername = username;
      _replyingToCommentId = commentId;
    });
    _focusNode.requestFocus();
  }

  void _toggleReplies(String commentId) {
    setState(() {
      _expandedReplies[commentId] = !(_expandedReplies[commentId] ?? false);
    });
  }

  void _navigateToProfile(String userId) {
    final currentUserId = FirebaseAuth.instance.currentUser?.uid;

    if (currentUserId != null && userId == currentUserId) {
      Navigator.pop(context);
      if (Get.currentRoute == '/profile') {
        print('📱 Already on profile screen');
      } else {
        Get.toNamed('/profile');
      }
      _profileController.refreshCounters(currentUserId);
    } else {
      print('📱 [CommentsBottomSheet] Navigating to user profile: $userId');
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => UserProfileScreen(userId: userId),
        ),
      );
    }
  }

  String _getTimeAgo(Timestamp? timestamp) {
    if (timestamp == null) return '';
    final date = timestamp.toDate();
    final now = DateTime.now();
    final diff = now.difference(date);
    if (diff.inSeconds < 60) return 'now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m';
    if (diff.inHours < 24) return '${diff.inHours}h';
    if (diff.inDays < 7) return '${diff.inDays}d';
    if (diff.inDays < 30) return '${(diff.inDays / 7).floor()}w';
    if (diff.inDays < 365) return '${(diff.inDays / 30).floor()}mo';
    return '${(diff.inDays / 365).floor()}y';
  }

  // ============================================================
  // ⚡ ПАКЕТНАЯ ДОГРУЗКА ПРОФИЛЕЙ
  // Один запрос на 30 пользователей вместо отдельного запроса на каждого.
  // Если правила Firestore не разрешают такие запросы, падаем на обычные get().
  // ============================================================
  void _ensureUsers(List<QueryDocumentSnapshot> docs) {
    final missing = <String>{};
    for (final d in docs) {
      final data = d.data() as Map<String, dynamic>;
      final id = data['userId']?.toString() ?? '';
      if (id.isNotEmpty && !_userCache.containsKey(id) && !_requestedUsers.contains(id)) {
        missing.add(id);
      }
    }
    if (missing.isEmpty) return;

    _requestedUsers.addAll(missing);
    unawaited(_fetchUsers(missing.toList()));
  }

  void _putUserDoc(DocumentSnapshot doc) {
    if (!doc.exists) return;
    final data = (doc.data() as Map<String, dynamic>?) ?? {};
    _userCache[doc.id] = {
      'username': data['username']?.toString() ?? '',
      'avatarUrl': data['avatarUrl']?.toString() ?? '',
    };
  }

  Future<void> _fetchUsers(List<String> ids) async {
    try {
      final chunks = <List<String>>[];
      for (int i = 0; i < ids.length; i += 30) {
        chunks.add(ids.sublist(i, math.min(i + 30, ids.length)));
      }

      final results = await Future.wait(chunks.map((chunk) => FirebaseFirestore.instance
          .collection('users')
          .where(FieldPath.documentId, whereIn: chunk)
          .get()));

      for (final qs in results) {
        for (final doc in qs.docs) {
          _putUserDoc(doc);
        }
      }
    } catch (e) {
      print('⚠️ [Comments] Batch user fetch failed, falling back to single reads: $e');
      try {
        final docs = await Future.wait(ids.map(
            (id) => FirebaseFirestore.instance.collection('users').doc(id).get()));
        for (final doc in docs) {
          _putUserDoc(doc);
        }
      } catch (e2) {
        print('❌ Error fetching user data: $e2');
        _requestedUsers.removeAll(ids); // чтобы можно было попробовать ещё раз
      }
    }

    if (mounted) setState(() {});
  }

  // ============================================================
  // Скелетон: показываем сразу, пока приходят первые данные
  // ============================================================
  Widget _buildSkeleton() {
    Widget bar(double w, double h) => Container(
          width: w,
          height: h,
          decoration: BoxDecoration(
            color: Colors.grey[200],
            borderRadius: BorderRadius.circular(6),
          ),
        );

    return ListView.builder(
      physics: const NeverScrollableScrollPhysics(),
      itemCount: 6,
      itemBuilder: (context, index) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: Colors.grey[200], shape: BoxShape.circle),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    bar(90, 12),
                    const SizedBox(height: 8),
                    bar(double.infinity, 14),
                    const SizedBox(height: 6),
                    bar(160, 14),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomPadding = MediaQuery.viewInsetsOf(context).bottom;
    final keyboardOpen = bottomPadding > 0;

    return GestureDetector(
      onTap: () => FocusScope.of(context).unfocus(),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: keyboardOpen ? 0.9 : 0.6,
        minChildSize: 0.4,
        maxChildSize: 0.9,
        builder: (context, scrollController) {
          _listController = scrollController;

          return LayoutBuilder(builder: (context, sheet) {
            // сразу после кадра: во время построения менять другой экран нельзя
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) widget.onHeightChanged?.call(sheet.maxHeight);
            });

            return Container(
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
            ),
            child: Column(
              children: [
                Container(
                  margin: const EdgeInsets.only(top: 10, bottom: 12),
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey[300],
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),

                const Text(
                  'Comments',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Colors.black),
                ),
                const SizedBox(height: 12),
                const Divider(height: 1, thickness: 1, color: Color(0xFFF2F2F7)),

                Expanded(
                  child: StreamBuilder<QuerySnapshot>(
                    stream: _commentsStream,
                    builder: (context, snapshot) {
                      if (snapshot.hasError) {
                        return const EmptyState(
                          icon: PhosphorIconsBold.warningCircle,
                          title: 'Something went wrong',
                          subtitle: 'Failed to load comments',
                        );
                      }

                      if (!snapshot.hasData) {
                        return _buildSkeleton();
                      }

                      final comments = snapshot.data!.docs;

                      if (comments.isEmpty) {
                        return const EmptyState(
                          icon: PhosphorIconsBold.chatCircle,
                          title: 'No comments yet',
                          subtitle: 'Be the first to comment',
                        );
                      }

                      // Фоновая догрузка свежих профилей (после построения кадра)
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) _ensureUsers(comments);
                      });

                      final rootComments = comments
                          .where((doc) {
                            final data = doc.data() as Map<String, dynamic>;
                            return data['replyToCommentId'] == null;
                          })
                          .toList();

                      return ListView.builder(
                        controller: scrollController,
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        itemCount: rootComments.length,
                        itemBuilder: (context, index) {
                          return _buildCommentTile(rootComments[index], comments);
                        },
                      );
                    },
                  ),
                ),

                if (_replyingToUserId != null)
                  Container(
                    margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
                    padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF2F2F7),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      children: [
                        const Icon(PhosphorIconsBold.arrowBendUpLeft, size: 16, color: Color(0xFF8E8E93)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Replying to @$_replyingToUsername',
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: Colors.black),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _cancelReply,
                          child: const Icon(PhosphorIconsBold.x, size: 16, color: Color(0xFF8E8E93)),
                        ),
                      ],
                    ),
                  ),

                Container(
                  color: Colors.white,
                  padding: EdgeInsets.fromLTRB(12, 8, 12, keyboardOpen ? bottomPadding + 8 : 8),
                  child: SafeArea(
                    top: false,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Expanded(
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 44),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF2F2F7),
                              borderRadius: BorderRadius.circular(22),
                            ),
                            child: TextField(
                              controller: _controller,
                              focusNode: _focusNode,
                              minLines: 1,
                              maxLines: 4,
                              keyboardType: TextInputType.multiline,
                              textCapitalization: TextCapitalization.sentences,
                              cursorColor: Colors.black,
                              decoration: InputDecoration(
                                hintText: _replyingToUserId != null
                                    ? 'Reply to @$_replyingToUsername...'
                                    : 'Add a comment...',
                                hintStyle: const TextStyle(fontSize: 15, color: Color(0xFF8E8E93)),
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: const EdgeInsets.symmetric(vertical: 12),
                                isDense: true,
                              ),
                              style: const TextStyle(fontSize: 15, color: Colors.black),
                              onSubmitted: (_) => _addComment(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        // ⚡ Перерисовывается только кнопка, а не весь список
                        ValueListenableBuilder<TextEditingValue>(
                          valueListenable: _controller,
                          builder: (context, value, _) {
                            final bool canSend = value.text.trim().isNotEmpty && !_isSending;
                            return GestureDetector(
                              onTap: canSend ? _addComment : null,
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                width: 44,
                                height: 44,
                                decoration: BoxDecoration(
                                  color: canSend ? Colors.black : const Color(0xFFF2F2F7),
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  PhosphorIconsBold.arrowUp,
                                  size: 20,
                                  color: canSend ? Colors.white : const Color(0xFF8E8E93),
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
          });
        },
      ),
    );
  }

  // ============================================================
  // 🔥 ПОСТРОЕНИЕ КОММЕНТАРИЯ
  // Данные пользователя берём из кэша, а пока его нет, из самого комментария.
  // Никаких FutureBuilder и IntrinsicHeight на каждый комментарий.
  // ============================================================
  Widget _buildCommentTile(DocumentSnapshot commentDoc, List<DocumentSnapshot> allComments,
      {bool isReply = false}) {
    final comment = commentDoc.data() as Map<String, dynamic>;
    final currentUser = FirebaseAuth.instance.currentUser;
    final commentId = commentDoc.id;
    final likedBy = List<String>.from(comment['likedBy'] ?? []);
    final isLiked = currentUser != null && likedBy.contains(currentUser.uid);
    final timestamp = comment['createdAt'] as Timestamp?;
    final userId = comment['userId'] as String? ?? '';

    final replies = allComments
        .where((doc) {
          final data = doc.data() as Map<String, dynamic>;
          return data['replyToCommentId'] == commentId;
        })
        .toList();

    final hasReplies = replies.isNotEmpty;
    final isExpanded = _expandedReplies[commentId] ?? false;

    final cachedUser = _userCache[userId];
    final String currentUsername =
        (cachedUser != null && (cachedUser['username'] ?? '').isNotEmpty)
            ? cachedUser['username']!
            : (comment['username']?.toString() ?? 'User');
    final String currentAvatar =
        (cachedUser != null && (cachedUser['avatarUrl'] ?? '').isNotEmpty)
            ? cachedUser['avatarUrl']!
            : (comment['userAvatar']?.toString() ?? '');

    final double avatarSize = isReply ? 28 : 38;

    return Column(
      children: [
        Padding(
          // вложенность только на один уровень, чтобы текст не сжимался
          padding: EdgeInsets.fromLTRB(isReply ? 66 : 16, 10, 12, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              GestureDetector(
                onTap: () => _navigateToProfile(userId),
                child: Container(
                  width: avatarSize,
                  height: avatarSize,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.grey[200],
                    image: currentAvatar.isNotEmpty
                        ? DecorationImage(
                            // ⚡ Аватарка декодируется в маленьком размере
                            image: CachedNetworkImageProvider(currentAvatar, maxWidth: 120),
                            fit: BoxFit.cover,
                          )
                        : null,
                  ),
                  child: currentAvatar.isEmpty
                      ? Icon(PhosphorIconsFill.user, color: Colors.grey[400], size: avatarSize / 2)
                      : null,
                ),
              ),
              const SizedBox(width: 12),

              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        GestureDetector(
                          onTap: () => _navigateToProfile(userId),
                          child: Text(
                            currentUsername,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              color: Colors.black,
                            ),
                          ),
                        ),
                        if (timestamp != null) ...[
                          const SizedBox(width: 6),
                          Text(
                            _getTimeAgo(timestamp),
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.grey[500],
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),

                    Text(
                      comment['text'] ?? '',
                      style: TextStyle(
                        fontSize: 15,
                        color: Colors.grey[900],
                        fontWeight: FontWeight.w400,
                        height: 1.4,
                      ),
                    ),

                    if (comment['replyToUsername'] != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          'Replying to @${comment['replyToUsername']}',
                          style: TextStyle(
                            fontSize: 12,
                            color: Colors.grey[500],
                          ),
                        ),
                      ),

                    const SizedBox(height: 6),

                    GestureDetector(
                      onTap: () => _setReply(
                        userId,
                        currentUsername,
                        commentDoc.id,
                      ),
                      child: Text(
                        'Reply',
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.grey[600],
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              Container(
                margin: const EdgeInsets.only(left: 8),
                child: GestureDetector(
                  onTap: () => _toggleLike(
                    commentId,
                    likedBy,
                    comment['likes'] ?? 0,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isLiked ? PhosphorIconsFill.heart : PhosphorIconsBold.heart,
                          color: isLiked ? const Color(0xFFFF3B30) : Colors.grey[400],
                          size: 18,
                        ),
                        if ((comment['likes'] ?? 0) > 0)
                          Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(
                              '${comment['likes']}',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: isLiked ? Colors.black : Colors.grey[600],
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
        ),

        if (hasReplies)
          Column(
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 66, right: 16, bottom: 6),
                child: GestureDetector(
                  onTap: () => _toggleReplies(commentId),
                  child: Row(
                    children: [
                      Container(
                        width: 24,
                        height: 2,
                        color: Colors.grey[300],
                      ),
                      const SizedBox(width: 12),
                      Text(
                        isExpanded ? 'Hide replies' : 'View ${replies.length} repl${replies.length == 1 ? 'y' : 'ies'}',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: Colors.grey[600],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              if (isExpanded)
                ...replies.map((replyDoc) => _buildCommentTile(replyDoc, allComments, isReply: true)),
            ],
          ),
      ],
    );
  }
}