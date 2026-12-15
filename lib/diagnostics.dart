import 'dart:async';

class DiagnosticEntry {
  DiagnosticEntry(this.message, {DateTime? timestamp})
    : timestamp = timestamp ?? DateTime.now();
  final DateTime timestamp;
  final String message;

  @override
  String toString() => '${timestamp.toIso8601String()} $message';
}

class DiagnosticLog {
  DiagnosticLog({this.maxEntries = 200});
  final int maxEntries;
  final List<DiagnosticEntry> _entries = [];
  final _changes = StreamController<List<DiagnosticEntry>>.broadcast();

  List<DiagnosticEntry> get entries => List.unmodifiable(_entries);
  Stream<List<DiagnosticEntry>> get changes => _changes.stream;

  void add(String message) {
    _entries.add(DiagnosticEntry(message));
    if (_entries.length > maxEntries) _entries.removeAt(0);
    _changes.add(entries);
  }

  void clear() {
    _entries.clear();
    _changes.add(entries);
  }

  String export() => _entries.join('\n');

  void dispose() => _changes.close();
}
