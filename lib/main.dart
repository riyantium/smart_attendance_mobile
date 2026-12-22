// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import 'app/attendance_shell.dart';
export 'app/attendance_shell.dart' show AttendanceHome;

void main() => runApp(const AttendanceApp());

class AttendanceApp extends StatelessWidget {
  const AttendanceApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Smart Attendance Mobile',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
      useMaterial3: true,
    ),
    home: const AttendanceHome(),
    darkTheme: ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: Colors.indigo,
        brightness: Brightness.dark,
      ),
    ),
  );
}
