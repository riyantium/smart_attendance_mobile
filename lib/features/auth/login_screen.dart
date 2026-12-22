// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

class LoginScreen extends StatelessWidget {
  const LoginScreen({
    super.key,
    required this.username,
    required this.password,
    required this.authBusy,
    required this.obscurePassword,
    required this.user,
    required this.login,
    required this.demoLogin,
    required this.logout,
    required this.togglePassword,
  });
  final TextEditingController username;
  final TextEditingController password;
  final bool authBusy;
  final bool obscurePassword;
  final Map<String, dynamic>? user;
  final void Function(String, String) login;
  final void Function(String) demoLogin;
  final VoidCallback logout;
  final VoidCallback togglePassword;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Sign in',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          ),
          TextField(
            controller: username,
            enabled: !authBusy,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Username or email'),
          ),
          TextField(
            controller: password,
            enabled: !authBusy,
            obscureText: obscurePassword,
            onSubmitted: (_) => login(username.text, password.text),
            decoration: InputDecoration(
              labelText: 'Password',
              suffixIcon: IconButton(
                tooltip: obscurePassword ? 'Show password' : 'Hide password',
                onPressed: authBusy ? null : togglePassword,
                icon: Icon(
                  obscurePassword ? Icons.visibility : Icons.visibility_off,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: authBusy
                ? null
                : () => login(username.text, password.text),
            icon: authBusy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.login),
            label: Text(authBusy ? 'Signing in...' : 'Sign in'),
          ),
          if (kDebugMode) ...[
            const Divider(),
            const Text('Development-only demo login'),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: authBusy ? null : () => demoLogin('faculty-1'),
                  child: const Text('Demo faculty'),
                ),
                OutlinedButton(
                  onPressed: authBusy ? null : () => demoLogin('student-1'),
                  child: const Text('Demo student'),
                ),
              ],
            ),
          ],
          if (user != null) ...[
            Text('${user!['name']} - ${user!['role']}'),
            TextButton(
              onPressed: authBusy ? null : logout,
              child: const Text('Log out'),
            ),
          ],
        ],
      ),
    ),
  );
}
