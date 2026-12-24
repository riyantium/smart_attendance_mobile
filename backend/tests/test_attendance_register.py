import csv
import io
from datetime import date, datetime, timezone

from openpyxl import load_workbook

from app.attendance_register import render_register, safe_text
from .conftest import login
from .test_api import auth
from .test_academics import setup_academics


def sample_lectures():
    return [dict(id=f'l{i}', local_date=date(2026, 12, 24),
                 starts_at=datetime(2026, 12, 24, hour, tzinfo=timezone.utc),
                 subject='Networks', subject_code='NET', year='2026', semester=3,
                 division='A', batch=None, faculty='Teacher') for i, hour in enumerate((9, 11))]


def test_register_layout_and_ineligible_totals():
    lectures = sample_lectures()
    students = [dict(prn='001', name='=Unsafe', values={'l0': True, 'l1': False}),
                dict(prn='002', name='Student B', values={'l1': True}),
                dict(prn='003', name='Student C', values={})]
    sheet = load_workbook(render_register(lectures, students, {}, 'xlsx')).active
    assert [c.value for c in sheet[6]] == ['Sr. No.', 'PRN', 'Student Name', '24/12 09:00 (1)',
        '24/12 11:00 (2)', 'Total Present', 'Total Absent', 'Attendance %']
    assert [c.value for c in sheet[7]][:5] == [1, '001', "'=Unsafe", 'P', 'A']
    assert sheet['H7'].value == .5 and sheet['H7'].number_format == '0.00%'
    assert sheet['D8'].value == '—' and sheet['H8'].value == 1
    assert sheet['H9'].value == 'N/A'
    assert sheet['F7'].value == '=COUNTIF(D7:E7,"P")'
    assert sheet.freeze_panes == 'D7' and sheet.page_setup.orientation == 'landscape'
    assert sheet['D7'].fill.fgColor.rgb != sheet['E7'].fill.fgColor.rgb
    rows = list(csv.reader(io.StringIO(render_register(lectures, students, {}, 'csv').getvalue().decode('utf-8-sig'))))
    assert rows[0][0:3] == ['Sr. No.', 'PRN', 'Student Name']
    assert rows[2][0:5] == ['2', '002', 'Student B', '—', 'P']
    assert rows[3][-1] == 'N/A'
    for value in ('=1+1', '+cmd', '-1', '@cmd', '\tformula', '  =1'):
        assert safe_text(value).startswith("'")


def test_register_authorization_and_preserved_offerings(client):
    admin, day, offering, faculty, student, enrollment = setup_academics(client)
    offer = client.get('/academics/manage/offerings', headers=auth(admin)).json()[0]
    other_profile = next(r for r in client.get('/academics/manage/students', headers=auth(admin)).json()
                         if r['user_id'] == 'student-2')
    added = client.post('/academics/manage/class_enrollments', headers=auth(admin), json={
        'student_id': other_profile['id'], 'division_id': offer['division_id'], 'batch_id': offer['batch_id'],
        'roll_number': '2', 'starts_on': day})
    assert added.status_code == 201
    faculty_token, student_token, other = (login(client, x) for x in ('faculty-1', 'student-1', 'student-2'))
    planned = client.post('/academics/lectures', headers=auth(faculty_token), json={
        'offering_id': offering, 'local_date': day, 'start_time': '10:00', 'reason': 'Test'})
    assert planned.status_code == 200
    started = client.post(f"/academics/lectures/{planned.json()['id']}/start", headers=auth(faculty_token)).json()
    qr = client.get(f"/sessions/{started['session_id']}/qr", headers=auth(faculty_token)).json()['qr_token']
    assert client.post('/attendance/verify', headers=auth(student_token), json={
        'qr_token': qr, 'ble_id': started['ble_id'], 'ble_challenge': 'test-placeholder-1234'}).status_code == 200
    assert client.post(f"/sessions/{started['session_id']}/close", headers=auth(faculty_token)).status_code == 200
    assert client.get('/academics/exports/subject?format=csv').status_code == 401
    own = client.get('/academics/exports/subject?format=csv', headers=auth(student_token))
    assert own.status_code == 200 and 'P1' in own.text and 'P2' not in own.text
    other_report = client.get('/academics/exports/subject?format=csv', headers=auth(other))
    assert 'P1' not in other_report.text
    register = client.get('/academics/exports/subject?format=csv', headers=auth(admin))
    assert 'P2' in register.text and '—,0,0,N/A' in register.text
    no_eligible = client.get('/academics/exports/subject?format=csv&offering_id=' + offering, headers=auth(other))
    assert 'P2' in no_eligible.text and 'N/A' in no_eligible.text
    subject = client.get('/academics/manage/subjects', headers=auth(admin)).json()[0]
    assert client.patch('/academics/manage/subjects/' + subject['id'], headers=auth(admin),
                        json={'name': 'Updated Networks'}).status_code == 200
    assert client.get('/academics/manage/offerings', headers=auth(admin)).json()[0]['id'] == offering
    assert client.get('/academics/manage/enrollments', headers=auth(admin)).json()[0]['id'] == enrollment
    assert client.get('/academics/manage/assignments', headers=auth(admin)).json()[0]['faculty_id'] == faculty
