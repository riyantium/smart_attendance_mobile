import '../../api_client.dart';

const academicNames = <String, String>{
  'departments': 'Departments',
  'years': 'Academic years',
  'programs': 'Programs',
  'semesters': 'Semesters',
  'divisions': 'Divisions',
  'batches': 'Practical batches',
  'subjects': 'Subjects',
  'students': 'Student profiles',
  'faculty': 'Faculty profiles',
  'offerings': 'Subject offerings',
  'assignments': 'Faculty assignments',
  'class_enrollments': 'Class enrollments',
  'enrollments': 'Subject enrollments',
  'timetables': 'Timetables',
  'users': 'User accounts',
};

const academicLabels = <String, String>{
  'name': 'Name',
  'code': 'Code',
  'active': 'Active',
  'department_id': 'Department',
  'year_id': 'Academic year',
  'program_id': 'Program',
  'study_year': 'Year of study',
  'number': 'Semester number',
  'semester_id': 'Semester',
  'division_id': 'Division',
  'batch_id': 'Practical batch',
  'subject_id': 'Subject',
  'classification': 'Class type',
  'user_id': 'User account',
  'prn': 'Student registration number',
  'roll_number': 'Roll number',
  'institutional_id': 'Faculty identifier',
  'offering_id': 'Subject offering',
  'faculty_id': 'Faculty member',
  'student_id': 'Student',
  'starts_on': 'Start date',
  'ends_on': 'End date',
  'weekday': 'Day of week',
  'starts_at': 'Start time',
  'ends_at': 'End time',
  'one_date': 'Lecture date',
  'room': 'Classroom or laboratory',
};

const academicSetupOrder = [
  'departments',
  'years',
  'programs',
  'semesters',
  'divisions',
  'batches',
  'subjects',
  'students',
  'faculty',
  'offerings',
  'class_enrollments',
  'assignments',
  'enrollments',
  'timetables',
];

/// Uses existing paginated admin endpoints. IDs stay in the data model.
class AcademicCatalog {
  AcademicCatalog(this.api, this.schema);
  final ApiClient api;
  final Map<String, dynamic> schema;
  final Map<String, List<Map<String, dynamic>>> rows = {};
  final Map<String, Future<void>> _loading = {};

  Future<void> load(String kind) => _loading.putIfAbsent(kind, () async {
    rows[kind] = await fetch(kind);
    await loadReferences(kind);
  });

  Future<void> loadReferences(String kind) async {
    final dependencies = <String>{};
    for (final field in schema[kind] as List? ?? const []) {
      final ref = field['reference'] as String?;
      if (ref != null) dependencies.add(ref);
    }
    await Future.wait(dependencies.map(load));
  }

  Future<List<Map<String, dynamic>>> fetch(String kind) async {
    final result = <Map<String, dynamic>>[];
    for (var offset = 0; offset < 10000; offset += 100) {
      final page = kind == 'users'
          ? await api.users(offset: offset)
          : await api.academicGet('manage/$kind?limit=100&offset=$offset')
                as List;
      result.addAll(page.map((v) => Map<String, dynamic>.from(v as Map)));
      if (page.length < 100) return result;
    }
    throw ApiException(
      413,
      'This selection has too many entries. Contact your administrator.',
    );
  }

  Map<String, dynamic>? find(String kind, Object? id) {
    for (final row in rows[kind] ?? const []) {
      if (row['id'] == id) return row;
    }
    return null;
  }

  String label(String kind, Map<String, dynamic> row) {
    String relation(String field, String table) {
      final related = find(table, row[field]);
      return related == null
          ? 'Unavailable ${academicLabels[field]?.toLowerCase() ?? 'entry'}'
          : label(table, related);
    }

    String text;
    switch (kind) {
      case 'users':
        text =
            '${row['name']} (${row['username'] ?? row['email'] ?? row['role']})';
      case 'students':
        text = '${relation('user_id', 'users')} · ${row['prn']}';
      case 'faculty':
        text = '${relation('user_id', 'users')} · ${row['institutional_id']}';
      case 'programs':
        text =
            '${row['name']} (${row['code']}) · ${relation('department_id', 'departments')}';
      case 'subjects':
        text =
            '${row['name']} (${row['code']}) · ${relation('program_id', 'programs')}';
      case 'semesters':
        text =
            '${relation('program_id', 'programs')} · ${relation('year_id', 'years')} · Semester ${row['number']}';
      case 'divisions':
        text = '${row['name']} · ${relation('semester_id', 'semesters')}';
      case 'batches':
        text = '${row['name']} · ${relation('division_id', 'divisions')}';
      case 'offerings':
        text =
            '${relation('subject_id', 'subjects')} · ${relation('division_id', 'divisions')}${row['batch_id'] == null ? '' : ' · ${relation('batch_id', 'batches')}'}';
      case 'assignments':
        text =
            '${relation('faculty_id', 'faculty')} · ${relation('offering_id', 'offerings')}';
      case 'enrollments':
        text =
            '${relation('student_id', 'students')} · ${relation('offering_id', 'offerings')}';
      case 'class_enrollments':
        text =
            '${relation('student_id', 'students')} · ${relation('division_id', 'divisions')}';
      case 'timetables':
        text =
            '${relation('offering_id', 'offerings')} · ${row['starts_at']}–${row['ends_at']}';
      default:
        text =
            '${row['name'] ?? academicNames[kind] ?? 'Entry'}${row['code'] == null ? '' : ' (${row['code']})'}';
    }
    return row['active'] == false ? '$text · inactive' : text;
  }

  /// Match the backend's natural keys before creating or retrying a request.
  Map<String, dynamic>? duplicate(
    String kind,
    Map<String, dynamic> values,
    List<Map<String, dynamic>> existing,
  ) {
    final keys =
        <String, List<List<String>>>{
          'departments': [
            ['code'],
          ],
          'years': [
            ['name'],
          ],
          'programs': [
            ['department_id', 'code'],
          ],
          'semesters': [
            ['year_id', 'program_id', 'number'],
          ],
          'divisions': [
            ['semester_id', 'name'],
          ],
          'batches': [
            ['division_id', 'name'],
          ],
          'subjects': [
            ['program_id', 'code'],
          ],
          'students': [
            ['user_id'],
            ['prn'],
          ],
          'faculty': [
            ['user_id'],
            ['institutional_id'],
          ],
          'offerings': [
            ['subject_id', 'division_id', 'batch_id'],
          ],
          'assignments': [
            ['offering_id', 'faculty_id', 'starts_on'],
          ],
          'enrollments': [
            ['offering_id', 'student_id', 'starts_on'],
          ],
          'class_enrollments': [
            ['division_id', 'student_id', 'starts_on'],
            ['division_id', 'roll_number', 'starts_on'],
          ],
          'timetables': [
            [
              'offering_id',
              'faculty_id',
              'starts_on',
              'ends_on',
              'weekday',
              'one_date',
              'starts_at',
              'ends_at',
            ],
          ],
        }[kind] ??
        [values.keys.where((k) => k != 'active').toList()];
    for (final row in existing) {
      if (keys.any(
        (group) =>
            group.every((key) => '${row[key] ?? ''}' == '${values[key] ?? ''}'),
      )) {
        return row;
      }
    }
    return null;
  }
}
