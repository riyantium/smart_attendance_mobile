// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import '../../api_client.dart';

class AdminUsersScreen extends StatefulWidget {
  const AdminUsersScreen({super.key, required this.api});
  final ApiClient api;
  @override
  State<AdminUsersScreen> createState() => _AdminUsersScreenState();
}

class _AdminUsersScreenState extends State<AdminUsersScreen> {
  String search = '';
  int offset = 0;
  late Future<List<dynamic>> users = widget.api.users();

  void reload() => setState(() => users = widget.api.users(search: search, offset: offset));

  Future<void> edit([Map? user]) async {
    final name = TextEditingController(text: user?['name']?.toString());
    final username = TextEditingController();
    final email = TextEditingController(text: user?['email']?.toString());
    final password = TextEditingController();
    String role = user?['role']?.toString() ?? 'student';
    bool active = user?['active'] as bool? ?? true;
    final values = await showDialog<Map<String,dynamic>>(context: context, builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        title: Text(user == null ? 'Create account' : 'Edit account'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Full name')),
          if (user == null) TextField(controller: username, decoration: const InputDecoration(labelText: 'Username')),
          TextField(controller: email, decoration: const InputDecoration(labelText: 'Email')),
          TextField(controller: password, obscureText: true, decoration: InputDecoration(
            labelText: user == null ? 'Password' : 'New password (optional)')),
          DropdownButton<String>(value: role, items: [for (final r in ['student','faculty','admin'])
            DropdownMenuItem(value: r, child: Text(r))], onChanged: (v) => update(() => role = v!)),
          SwitchListTile(title: const Text('Active'), value: active, onChanged: (v) => update(() => active = v)),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, {
            'name': name.text.trim(), 'role': role, 'active': active,
            if (user == null) 'username': username.text.trim(),
            if (email.text.trim().isNotEmpty) 'email': email.text.trim(),
            if (password.text.isNotEmpty) 'password': password.text,
          }), child: const Text('Review'))],
      ),
    ));
    name.dispose(); username.dispose(); email.dispose(); password.dispose();
    if (values == null || !mounted) return;
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Confirm account changes?'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirm'))],
    ));
    if (confirmed != true) return;
    try {
      await widget.api.saveUser(values, id: user?['id'] as String?);
      reload();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) => Column(children: [
    TextField(decoration: const InputDecoration(labelText: 'Search accounts'),
      onSubmitted: (v) { search = v; offset = 0; reload(); }),
    FilledButton(onPressed: () => edit(), child: const Text('Create account')),
    FutureBuilder<List<dynamic>>(future: users, builder: (context, snapshot) {
      if (snapshot.hasError) return TextButton(onPressed: reload, child: const Text('Retry accounts'));
      if (!snapshot.hasData) return const LinearProgressIndicator();
      return Column(children: [for (final user in snapshot.data!) ListTile(
        title: Text('${user['name']}'), subtitle: Text("${user['username']} · ${user['role']}"),
        trailing: TextButton(onPressed: () => edit(user as Map), child: const Text('Edit')))]);
    }),
    Wrap(children: [TextButton(onPressed: offset == 0 ? null : () { offset -= 100; reload(); }, child: const Text('Previous')),
      TextButton(onPressed: () { offset += 100; reload(); }, child: const Text('Next'))]),
  ]);
}
