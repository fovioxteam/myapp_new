// lib/screens/guest_profile_screen.dart

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import '../services/auth_service.dart';
import '../widgets/empty_state.dart';

class GuestProfileScreen extends StatelessWidget {
  const GuestProfileScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: EmptyState(
        icon: PhosphorIconsBold.user,
        title: 'Your profile',
        subtitle: 'Sign up to manage your account',
        buttonText: 'Sign Up',
        onPressed: () => Get.find<AuthService>().requireAuth(),
      ),
    );
  }
}