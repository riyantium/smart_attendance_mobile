# Academic form reliability

The original form disposed its text controllers when the dialog result returned. Flutter can still be animating the outgoing route with text fields attached. Review also opened another dialog during that transition. The focused widget tests reproduced the disposed-controller and framework assertions.

The shared dialog now owns and disposes its controllers with its widget. Review and editing share one route. Save remains within the dialog so validation and API failures preserve input. A failed creation with an uncertain response checks existing entries before another submission. Natural keys and backend constraints help prevent duplicates.

Academic forms use named, searchable selections and filter dependent choices. Dates, times, weekdays, class types and numbers have appropriate controls. The management screen includes a setup guide. Start with accounts, departments and academic years, then programs, semesters, divisions, batches, subjects and profiles. Create offerings, class enrollments, faculty assignments and subject enrollments before timetables.

The production inspection used read-only queries and found no department or faculty profile creation from the failed attempts. All 15 attendance records remained present. Production data was left unchanged. This fix requires no backend deployment or migration.

Run `flutter analyze`, `flutter test`, and `python -m pytest -q` from `backend` for the backend suite. Set `TEST_POSTGRES_URL` to an isolated `attendance_test` database to include PostgreSQL integration tests. The form contract test creates a complete academic setup in isolated databases. Widget tests exercise the actual dialogs, selection dependencies, failed requests and navigation during asynchronous work.

Physical acceptance remains pending. Install the updated cloud APK, log in as admin and create a department, then complete the academic setup. On the two phones, log in as faculty and student, start an assigned lecture and verify secure GATT attendance. Check fallback, duplicate rejection, closure and finalized reports.
