// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api_client.dart';
import '../../shared/record_page.dart';

class AdminUsersScreen extends StatelessWidget {
  const AdminUsersScreen({super.key, required this.api});
  final ApiClient api;
  @override
  Widget build(BuildContext context) => RecordPage(
    load: api.users,
    title: 'Accounts — editing remains available through the admin API',
  );
}
