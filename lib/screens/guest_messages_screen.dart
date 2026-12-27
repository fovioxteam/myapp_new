// lib/screens/guest_messages_screen.dart

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import '../services/auth_service.dart';
import '../widgets/empty_state.dart';

class GuestMessagesScreen extends StatelessWidget {
  const GuestMessagesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: EmptyState(
        icon: PhosphorIconsBold.chatsCircle,
        title: 'Your messages',
        subtitle: 'Sign up to chat with your friends',
        buttonText: 'Sign Up',
        onPressed: () => Get.find<AuthService>().requireAuth(),
      ),
    );
  }
}