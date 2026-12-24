"""Permission-scoped, historical attendance registers and spreadsheet rendering."""
import csv
import io
from datetime import datetime, timezone

from openpyxl import Workbook
from openpyxl.styles import Alignment, Border, Font, PatternFill, Side
from openpyxl.utils import get_column_letter
from sqlalchemy import select, and_, or_
from sqlalchemy.orm import aliased

from . import academics as a, academic_service as svc
from .models import User


def safe_text(value):
    if isinstance(value, str) and (value.lstrip().startswith(('=', '+', '-', '@')) or
                                   value.startswith(('\t', '\r', '\n'))):
        return "'" + value
    return value


def register_data(db, filters, user, settings):
    """Use frozen eligibility and correction-aware opportunities, never legacy records."""
    l, o, d, s = a.lectures.c, a.offerings.c, a.divisions.c, a.semesters.c
    teacher = aliased(User)
    q = select(l.id, l.local_date, l.starts_at, o.id.label('offering_id'),
        a.subjects.c.name.label('subject'), a.subjects.c.code.label('subject_code'),
        a.years.c.name.label('year'), s.number.label('semester'), d.name.label('division'),
        a.batches.c.name.label('batch'), o.batch_id, teacher.name.label('faculty'), d.id.label('division_id'))
    q = q.select_from(a.lectures.join(a.offerings, l.offering_id == o.id)
        .join(a.subjects, o.subject_id == a.subjects.c.id)
        .join(a.divisions, o.division_id == d.id).join(a.semesters, d.semester_id == s.id)
        .join(a.years, s.year_id == a.years.c.id).outerjoin(a.batches, o.batch_id == a.batches.c.id)
        .join(a.faculty, l.faculty_id == a.faculty.c.id)
        .join(teacher, teacher.id == a.faculty.c.user_id))
    q = q.where(l.state == 'FINALIZED', l.local_date <= svc.local_day(settings))
    if user.role == 'faculty':
        q = q.where(l.faculty_id == svc.faculty_id(db, user))
    elif user.role == 'student':
        sid = svc.student_id(db, user)
        q = q.where(select(a.eligibility.c.student_id).where(
            a.eligibility.c.lecture_id == l.id, a.eligibility.c.student_id == sid).exists())
    elif user.role != 'admin':
        svc.fail('Forbidden', 403)
    for key, col in (('offering_id', l.offering_id), ('lecture_id', l.id), ('division_id', d.id),
                     ('batch_id', o.batch_id), ('semester_id', s.id), ('year_id', s.year_id),
                     ('department_id', a.programs.c.department_id)):
        if filters.get(key):
            if key == 'department_id':
                q = q.join(a.programs, a.programs.c.id == s.program_id)
            q = q.where(col == filters[key])
    if filters.get('from_date'):
        q = q.where(l.local_date >= filters['from_date'])
    if filters.get('to_date'):
        q = q.where(l.local_date <= filters['to_date'])
    lectures = list(db.execute(q.order_by(l.starts_at, l.id).limit(501)).mappings())
    if len(lectures) > 500:
        svc.fail('Register exceeds 500 lectures. Narrow the date range.', 413)
    ids = {r['id'] for r in lectures}
    rows = db.execute(svc.opportunities(db, filters, user).limit(50001)).mappings().all()
    if len(rows) > 50000 or (len(rows) + 1) * (len(lectures) + 6) > 500000:
        svc.fail('Register is too large. Narrow the filters.', 413)
    students = {}
    for row in rows:
        if row['lecture_id'] in ids:
            item = students.setdefault(row['student_id'], {'prn': row['prn'], 'name': row['student_name'], 'values': {}})
            item['values'][row['lecture_id']] = bool(row['present'])
    # Include the historical class roster so ineligible students show dashes and
    # zero-opportunity rows show N/A. Never expand beyond the authorized classes.
    roster_scopes = [and_(a.class_enrollments.c.division_id == r['division_id'],
        *([a.class_enrollments.c.batch_id == r['batch_id']] if r['batch_id'] else [])) for r in lectures]
    if not roster_scopes and filters.get('offering_id'):
        offer = a.offerings.c
        oq = select(offer.division_id, offer.batch_id).select_from(a.offerings
            .join(a.divisions, offer.division_id == a.divisions.c.id)
            .join(a.semesters, a.divisions.c.semester_id == a.semesters.c.id)
            .join(a.programs, a.semesters.c.program_id == a.programs.c.id)).where(offer.id == filters['offering_id'])
        for key, col in (('division_id', offer.division_id), ('batch_id', offer.batch_id),
                         ('semester_id', a.semesters.c.id), ('year_id', a.semesters.c.year_id),
                         ('department_id', a.programs.c.department_id)):
            if filters.get(key):
                oq = oq.where(col == filters[key])
        if user.role == 'faculty':
            oq = oq.where(select(a.assignments.c.id).where(a.assignments.c.offering_id == offer.id,
                a.assignments.c.faculty_id == svc.faculty_id(db, user)).exists())
        for division, batch in db.execute(oq):
            roster_scopes.append(and_(a.class_enrollments.c.division_id == division,
                *([a.class_enrollments.c.batch_id == batch] if batch else [])))
    if roster_scopes:
        ce, st = a.class_enrollments.c, a.students.c
        rq = select(st.id, st.prn, User.name).select_from(a.class_enrollments
            .join(a.students, ce.student_id == st.id).join(User.__table__, User.id == st.user_id))
        rq = rq.where(or_(*roster_scopes))
        start = min((r['local_date'] for r in lectures), default=filters.get('from_date') or svc.local_day(settings))
        end = max((r['local_date'] for r in lectures), default=filters.get('to_date') or svc.local_day(settings))
        rq = rq.where(ce.starts_on <= end, ce.ends_on.is_(None) | (ce.ends_on >= start))
        if user.role == 'student':
            rq = rq.where(st.user_id == user.id)
        if filters.get('student_id'):
            rq = rq.where(st.id == filters['student_id'])
        if filters.get('student_search'):
            term = filters['student_search']
            rq = rq.where(User.name.icontains(term, autoescape=True) | st.prn.icontains(term, autoescape=True))
        for sid, prn, name in db.execute(rq.distinct().limit(5001)):
            students.setdefault(sid, {'prn': prn, 'name': name, 'values': {}})
        if len(students) > 5000 or len(students) * (len(lectures) + 6) > 500000:
            svc.fail('Register is too large. Narrow the filters.', 413)
    return lectures, sorted(students.values(), key=lambda r: (r['name'].casefold(), r['prn']))


def render_register(lectures, students, filters, fmt):
    dates = [r['local_date'].strftime('%d/%m') for r in lectures]
    counts = {day: dates.count(day) for day in set(dates)}
    headers = ['Sr. No.', 'PRN', 'Student Name'] + [
        day if counts[day] == 1 else f"{day} {r['starts_at'].strftime('%H:%M')} ({i+1})"
        for i, (day, r) in enumerate(zip(dates, lectures))] + ['Total Present', 'Total Absent', 'Attendance %']
    def values(i, student):
        marks = [student['values'].get(r['id']) for r in lectures]
        present, absent = marks.count(True), marks.count(False)
        total = present + absent
        return [i, safe_text(str(student['prn'])), safe_text(student['name'])] + [
            'P' if v is True else 'A' if v is False else '—' for v in marks] + [
            present, absent, present / total if total else None]
    output = io.BytesIO()
    if fmt == 'csv':
        buffer = io.StringIO(newline='')
        writer = csv.writer(buffer)
        writer.writerow(headers)
        for i, student in enumerate(students, 1):
            row = values(i, student)
            row[-1] = 'N/A' if row[-1] is None else f'{row[-1]:.2%}'
            writer.writerow(row)
        output.write(buffer.getvalue().encode('utf-8-sig'))
    else:
        book = Workbook()
        sheet = book.active
        sheet.title = 'Attendance Register'
        def context(key, label, fallback='All / not specified'):
            items = sorted({str(r[key]) for r in lectures if r[key] is not None})
            return f'{label}: ' + (', '.join(items) if items else fallback)
        subjects = sorted({f"{r['subject']} ({r['subject_code']})" for r in lectures})
        metadata = [
            'Subject: ' + (', '.join(subjects) or 'Not specified'),
            ' · '.join([context('year', 'Academic year'), context('semester', 'Semester'), context('division', 'Division')]),
            ' · '.join([context('batch', 'Batch', 'All divisions'), context('faculty', 'Faculty')]),
            f"Date range: {filters.get('from_date') or 'Beginning'} – {filters.get('to_date') or 'Today'} · Generated UTC: {datetime.now(timezone.utc):%Y-%m-%d %H:%M}",
        ]
        for idx, text in enumerate(['Attendance Register'] + metadata, 1):
            sheet.merge_cells(start_row=idx, start_column=1, end_row=idx, end_column=len(headers))
            cell = sheet.cell(idx, 1, safe_text(text))
            cell.font = Font(bold=idx == 1, size=16 if idx == 1 else 11, color='FFFFFF' if idx == 1 else '17365D')
            if idx == 1:
                cell.fill = PatternFill('solid', fgColor='17365D')
        sheet.append(headers)
        border = Border(*( [Side(style='thin', color='CBD5E1')] * 4 ))
        for cell in sheet[6]:
            cell.font = Font(bold=True, color='FFFFFF')
            cell.fill = PatternFill('solid', fgColor='17365D')
            cell.alignment = Alignment(horizontal='center', wrap_text=True)
            cell.border = border
        for i, student in enumerate(students, 1):
            sheet.append(values(i, student))
            row_number = sheet.max_row
            if lectures:
                first, last = f'D{row_number}', f'{get_column_letter(3 + len(lectures))}{row_number}'
                sheet.cell(row_number, 4 + len(lectures), f'=COUNTIF({first}:{last},"P")')
                sheet.cell(row_number, 5 + len(lectures), f'=COUNTIF({first}:{last},"A")')
            for cell in sheet[sheet.max_row]:
                cell.border = border
                cell.alignment = Alignment(horizontal='left' if cell.column == 3 else 'center')
                color = {'P': 'C6EFCE', 'A': 'FFC7CE', '—': 'E7E6E6'}.get(cell.value) if 4 <= cell.column <= 3 + len(lectures) else None
                cell.fill = PatternFill('solid', fgColor=color or ('F1F5F9' if i % 2 == 0 else 'FFFFFF'))
                if cell.column > 3 + len(lectures):
                    cell.font = Font(bold=True)
            pct = sheet.cell(sheet.max_row, len(headers))
            if pct.value is None:
                pct.value = 'N/A'
            else:
                pct.number_format = '0.00%'
        for i in range(1, len(headers) + 1):
            sheet.column_dimensions[get_column_letter(i)].width = 30 if i == 3 else 17 if i > 3 + len(lectures) else 13
        sheet.freeze_panes = 'D7'
        sheet.print_title_rows = '1:6'
        sheet.sheet_properties.pageSetUpPr.fitToPage = True
        sheet.page_setup.orientation = 'landscape'
        sheet.page_setup.fitToWidth = 1
        sheet.page_setup.fitToHeight = 0
        book.save(output)
    output.seek(0)
    return output
