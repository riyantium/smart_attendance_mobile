"""Isolated in-process API load simulation. Never connects to a cloud service."""
import argparse
import json
import secrets
import statistics
import tempfile
import threading
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from fastapi.testclient import TestClient
from app.config import Settings
from app.main import create_app, utc_now
from app.models import User, AttendanceRecord
from app import academics as a
from app.academic_service import local_day
from app.security import b64url, unb64url, hash_password
from sqlalchemy import select, func


def run(size, workers):
    with tempfile.TemporaryDirectory() as directory:
        app = create_app(Settings(APP_ENV='development', DATABASE_URL='sqlite:///' +
            (Path(directory) / 'load.db').as_posix(), SECRET_KEY=secrets.token_hex(32),
            AUTO_CREATE_DB=True, ALLOW_DEMO_LOGIN=False, BLE_VERIFICATION_MODE='secure_gatt',
            QR_TTL_SECONDS=120))
        password = secrets.token_urlsafe(24)
        password_hash = hash_password(password)
        with app.state.session_factory() as db:
            for role, count in [('faculty', 2), ('student', size)]:
                for i in range(count):
                    uid = f'{role}-{i}'
                    db.add(User(id=uid, username=uid, name=uid, role=role, active=True,
                        password_hash=password_hash, created_at=utc_now(), updated_at=utc_now()))
            db.commit()
            day = local_day(app.state.settings)
            def add(table, **values):
                db.execute(table.insert().values(**values))
            add(a.departments,id='d',name='Load',code='D')
            add(a.years,id='y',name='Load year',starts_on=day,ends_on=day)
            add(a.programs,id='p',department_id='d',name='Program',code='P')
            add(a.semesters,id='sem',year_id='y',program_id='p',study_year=1,number=1)
            add(a.subjects,id='sub',program_id='p',name='Networks',code='N',classification='theory')
            for i in range(2):
                add(a.divisions,id=f'div{i}',semester_id='sem',name=str(i))
                add(a.faculty,id=f'f{i}',user_id=f'faculty-{i}',department_id='d',institutional_id=f'F{i}')
                add(a.offerings,id=f'o{i}',subject_id='sub',division_id=f'div{i}')
                add(a.assignments,id=f'a{i}',offering_id=f'o{i}',faculty_id=f'f{i}',starts_on=day)
            for i in range(size):
                add(a.students,id=f's{i}',user_id=f'student-{i}',prn=f'P{i}',roll_number=str(i))
                add(a.class_enrollments,id=f'c{i}',student_id=f's{i}',division_id=f'div{i%2}',
                    roll_number=str(i),starts_on=day)
                add(a.enrollments,id=f'e{i}',student_id=f's{i}',offering_id=f'o{i%2}',starts_on=day)
            db.commit()
        samples, errors, lock = [], Counter(), threading.Lock()
        def request(client, method, path, token=None, body=None, expected=200):
            start = time.perf_counter()
            response = client.request(method, path, headers={'Authorization':'Bearer '+token} if token else {}, json=body)
            elapsed = (time.perf_counter()-start)*1000
            with lock:
                samples.append(elapsed)
                if response.status_code != expected:
                    errors[f'{method} {path.split("/")[1]} {response.status_code}'] += 1
            if response.status_code != expected:
                raise RuntimeError('Unexpected HTTP status ' + str(response.status_code))
            return response.json()
        start, cpu = time.perf_counter(), time.process_time()
        with TestClient(app) as client:
            def login(uid):
                auth = request(client, 'POST', '/auth/login', body={'identifier':uid,'password':password})
                return request(client, 'POST', '/auth/refresh', body={'refresh_token':auth['refresh_token']})['access_token']
            faculty = [login(f'faculty-{i}') for i in range(2)]
            sessions, keys = [], []
            for i, token in enumerate(faculty):
                lecture = request(client,'POST','/academics/lectures',token,
                                  {'offering_id':f'o{i}','local_date':day.isoformat(),'start_time':'09:00','reason':'Load test'})
                session = request(client,'POST',f"/academics/lectures/{lecture['id']}/start",token)
                key = Ed25519PrivateKey.generate()
                request(client,'POST',f"/sessions/{session['session_id']}/gatt-key",token,
                        {'algorithm':'Ed25519','public_key':b64url(key.public_key().public_bytes_raw())})
                sessions.append(session); keys.append(key)
            def student(i):
                token = login(f'student-{i}')
                j = i % 2; session = sessions[j]; sid = session['session_id']
                qr = request(client,'GET',f'/sessions/{sid}/qr',faculty[j])['qr_token']
                if i < 2:
                    code = request(client,'POST','/faculty-codes',faculty[j],
                                   {'session_id':sid,'student_id':f'student-{i}'})
                    request(client,'POST','/faculty-codes/submit',token,{'code':code['code']})
                    request(client,'POST',f"/faculty-codes/{code['code_id']}/confirm",faculty[j])
                    return
                challenge = request(client,'POST',f'/sessions/{sid}/proximity-challenges',token,{'qr_token':qr})
                proof = b64url(keys[j].sign(unb64url(challenge['challenge'])))
                body = {'qr_token':qr,'ble_id':session['ble_id'],'ble_challenge':'load-test-challenge',
                        'challenge_id':challenge['challenge_id'],'ble_signature':proof,'protocol_version':1}
                request(client,'POST','/attendance/verify',token,body)
                request(client,'POST','/attendance/verify',token,body,expected=409)
                if i % 10 == 0:
                    request(client,'GET','/faculty/dashboard',faculty[j])
                    request(client,'GET','/academics/analytics',token)
            with ThreadPoolExecutor(max_workers=workers) as pool:
                list(pool.map(student, range(size)))
            for i in range(2):
                request(client,'POST',f"/sessions/{sessions[i]['session_id']}/close",faculty[i])
                request(client,'GET','/academics/analytics',faculty[i])
                request(client,'GET','/academics/reports/student',faculty[i])
                request(client,'GET',f"/attendance/{sessions[i]['session_id']}",faculty[i])
            with app.state.session_factory() as db:
                count = db.scalar(select(func.count()).select_from(AttendanceRecord))
                duplicates = db.execute(select(AttendanceRecord.session_id, AttendanceRecord.student_id)
                    .group_by(AttendanceRecord.session_id, AttendanceRecord.student_id).having(func.count()>1)).all()
                assert count == size and not duplicates
        elapsed = time.perf_counter()-start
        ordered = sorted(samples)
        percentile = lambda p: round(ordered[min(len(ordered)-1, int((len(ordered)-1)*p))], 2)
        result = dict(students=size, workers=workers, requests=len(samples), seconds=round(elapsed,2),
            requests_per_second=round(len(samples)/elapsed,2), p50_ms=percentile(.5), p95_ms=percentile(.95),
            p99_ms=percentile(.99), cpu_seconds=round(time.process_time()-cpu,2), errors=dict(errors),
            attendance=count, duplicates=len(duplicates), database_pool=type(app.state.engine.pool).__name__)
        app.state.engine.dispose()
        return result


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--sizes', nargs='+', type=int, choices=[30,60,100], default=[30,60,100])
    parser.add_argument('--workers', type=int, default=4)
    args = parser.parse_args()
    if not 1 <= args.workers <= 16:
        parser.error('workers must be between 1 and 16')
    for size in args.sizes:
        print(json.dumps(run(size, args.workers)), flush=True)
