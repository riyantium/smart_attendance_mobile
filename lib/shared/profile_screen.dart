// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key, required this.user, required this.logout});
  final Map<String, dynamic> user;
  final VoidCallback logout;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${user['name']}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          Text('${user['role']}'),
          TextButton(onPressed: logout, child: const Text('Log out')),
        ],
      ),
    ),
  );
}
