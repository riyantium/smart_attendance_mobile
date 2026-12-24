from datetime import datetime, timezone
from io import BytesIO
from openpyxl import load_workbook

from .conftest import login
from .test_api import auth
from app.academic_service import planning
from .test_postgres import postgres_url
from app.config import Settings
from app.main import create_app, seed_demo_users
from fastapi.testclient import TestClient
from concurrent.futures import ThreadPoolExecutor
from app.academic_service import local_day

def setup_academics(client):
    admin = login(client, "admin-1")
    def create(kind, **data):
        response = client.post("/academics/manage/" + kind, headers=auth(admin), json=data)
        assert response.status_code == 201, response.text
        return response.json()["id"]
    day = local_day(client.app.state.settings).isoformat()
    dep = create("departments", name="Computing", code="CS")
    year = create("years", name="Academic year", starts_on=day, ends_on="2099-12-31")
    program = create("programs", department_id=dep, name="Program", code="P")
    sem = create("semesters", year_id=year, program_id=program, study_year=2, number=3)
    div = create("divisions", semester_id=sem, name="A")
    batch = create("batches", division_id=div, name="B1")
    subject = create("subjects", program_id=program, name="=Networks", code="NET", classification="practical")
    offering = create("offerings", subject_id=subject, division_id=div, batch_id=batch)
    faculty = create("faculty", user_id="faculty-1", department_id=dep, institutional_id="F1")
    student = create("students", user_id="student-1", prn="P1", roll_number="1")
    create("students", user_id="student-2", prn="P2", roll_number="2")
    create("class_enrollments", student_id=student, division_id=div, batch_id=batch, roll_number="1", starts_on=day)
    create("assignments", offering_id=offering, faculty_id=faculty, starts_on=day)
    enrollment = create("enrollments", offering_id=offering, student_id=student, starts_on=day)
    return admin, day, offering, faculty, student, enrollment

def test_academic_eligibility_reports_and_history(client):
    admin, day, offering, faculty, student, enrollment = setup_academics(client)
    f, s, other = (login(client, id) for id in ("faculty-1", "student-1", "student-2"))
    assert client.get("/academics/manage/departments", headers=auth(s)).status_code == 403
    response = client.post("/academics/lectures", headers=auth(f), json={
        "offering_id": offering, "local_date": day, "start_time": "10:00", "reason": "Extra class"})
    assert response.status_code == 200, response.text
    lecture = response.json()["id"]
    started = client.post(f"/academics/lectures/{lecture}/start", headers=auth(f))
    assert started.status_code == 200, started.text
    session = started.json()
    assert client.post(f"/academics/lectures/{lecture}/start", headers=auth(f)).status_code == 409
    qr = client.get(f"/sessions/{session['session_id']}/qr", headers=auth(f)).json()["qr_token"]
    body = {"qr_token": qr, "ble_id": session["ble_id"], "ble_challenge": "test-placeholder-1234"}
    assert client.post("/attendance/verify", headers=auth(other), json=body).status_code == 403
    assert client.post("/attendance/verify", headers=auth(s), json=body).status_code == 200
    assert client.post("/attendance/verify", headers=auth(s), json=body).status_code == 409
    assert client.post(f"/sessions/{session['session_id']}/close", headers=auth(f)).status_code == 200
    assert client.patch(f"/academics/manage/enrollments/{enrollment}", headers=auth(admin), json={"active": False}).status_code == 200
    result = client.get("/academics/analytics", headers=auth(s))
    assert result.status_code == 200, result.text
    assert result.json()["total"] == 1 and result.json()["percentage"] == 100
    assert client.get("/academics/analytics", headers=auth(other)).json()["percentage"] is None
    assert client.post(f"/academics/lectures/{lecture}/corrections", headers=auth(s),
                       json={"student_id": student, "decision": "ABSENT", "reason": "test"}).status_code == 403
    assert client.post(f"/academics/lectures/{lecture}/corrections", headers=auth(f),
                       json={"student_id": student, "decision": "ABSENT", "reason": "review"}).status_code == 200
    assert client.get("/academics/analytics", headers=auth(s)).json()["absent"] == 1
    csv = client.get("/academics/exports/lecture?format=csv", headers=auth(f))
    assert csv.status_code == 200 and "Sr. No.,PRN,Student Name" in csv.text
    assert ",A,0,1,0.00%" in csv.text
    xlsx = client.get("/academics/exports/lecture?format=xlsx", headers=auth(f))
    assert xlsx.status_code == 200
    workbook = load_workbook(BytesIO(xlsx.content))
    assert workbook.active.freeze_panes == "D7"
    assert workbook.active["D7"].value == "A"
    assert workbook.active["E7"].value == '=COUNTIF(D7:D7,"P")'

def test_planning():
    assert planning(0, 0, 75)["consecutive_present_needed"] is None
    assert planning(2, 4, 75) == {"consecutive_present_needed": 4, "future_misses_allowed": 0}
    assert planning(1, 2, 100)["consecutive_present_needed"] is None

def test_postgres_academic_workflow(postgres_url):
    app = create_app(Settings(APP_ENV="development", DATABASE_URL=postgres_url, SECRET_KEY="test-secret",
                              AUTO_CREATE_DB=False, ALLOW_DEMO_LOGIN=True, BLE_VERIFICATION_MODE="prototype"))
    with app.state.session_factory() as db:
        seed_demo_users(db)
    with TestClient(app) as client:
        test_academic_eligibility_reports_and_history(client)
    app.state.engine.dispose()

def test_schedule_conflicts_cancellation_and_rescheduling(client):
    admin, day, offering, faculty, student, _ = setup_academics(client)
    token = login(client, "faculty-1")
    schedule = dict(offering_id=offering, faculty_id=faculty, weekday=datetime.fromisoformat(day).weekday(),
                    starts_at="10:00", ends_at="11:00", room="Room A", starts_on=day, ends_on="2099-12-31")
    created = client.post("/academics/manage/timetables", headers=auth(admin), json=schedule)
    assert created.status_code == 201, created.text
    assert client.post("/academics/manage/timetables", headers=auth(admin), json=schedule).status_code == 409
    prepared = client.post(f"/academics/timetables/{created.json()['id']}/prepare",
                           headers=auth(token), json={"local_date": day})
    assert prepared.status_code == 200, prepared.text
    lecture = prepared.json()["id"]
    assert client.post(f"/academics/lectures/{lecture}/reschedule", headers=auth(token),
                       json={"starts_at": day + "T12:00:00+05:30", "reason": "Room change"}).status_code == 200
    assert client.post(f"/academics/lectures/{lecture}/cancel", headers=auth(token),
                       json={"reason": "Cancelled"}).status_code == 200
    assert client.post(f"/academics/lectures/{lecture}/start", headers=auth(token)).status_code == 409
    assert client.get("/academics/analytics", headers=auth(login(client, "student-1"))).json()["total"] == 0

def test_independent_faculty_sessions(client):
    from app.models import User
    from app.main import utc_now
    admin, day, offering, faculty, _, _ = setup_academics(client)
    def create(kind, **data):
        r = client.post("/academics/manage/" + kind, headers=auth(admin), json=data)
        assert r.status_code == 201, r.text
        return r.json()["id"]
    with client.app.state.session_factory() as db:
        db.add(User(id="faculty-2", username="faculty-2", name="Second faculty", role="faculty",
                    active=True, created_at=utc_now(), updated_at=utc_now()))
        db.commit()
    departments = client.get("/academics/manage/departments", headers=auth(admin)).json()
    semesters = client.get("/academics/manage/semesters", headers=auth(admin)).json()
    division = create("divisions", semester_id=semesters[0]["id"], name="B")
    subject = client.get("/academics/manage/subjects", headers=auth(admin)).json()[0]["id"]
    second = create("offerings", subject_id=subject, division_id=division)
    f2 = create("faculty", user_id="faculty-2", department_id=departments[0]["id"], institutional_id="F2")
    create("assignments", offering_id=second, faculty_id=f2, starts_on=day)
    tokens = [login(client, x) for x in ("faculty-1", "faculty-2")]
    lectures = []
    for token, off in zip(tokens, (offering, second)):
        r = client.post("/academics/lectures", headers=auth(token), json={"offering_id": off,
            "local_date": day, "start_time": "10:00", "reason": "Extra"})
        assert r.status_code == 200, r.text
        lectures.append(r.json()["id"])
    assert client.post(f"/academics/lectures/{lectures[0]}/start", headers=auth(tokens[1])).status_code == 403
    def start(pair):
        token, lecture = pair
        return client.post(f"/academics/lectures/{lecture}/start", headers=auth(token)).status_code
    with ThreadPoolExecutor(max_workers=2) as pool:
        assert list(pool.map(start, zip(tokens, lectures))) == [200, 200]

def test_academic_secure_gatt_eligibility(client):
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    from app.security import b64url, unb64url
    _, day, offering, _, _, _ = setup_academics(client)
    client.app.state.settings.ble_verification_mode = "secure_gatt"
    faculty, student, other = (login(client, x) for x in ("faculty-1", "student-1", "student-2"))
    planned = client.post("/academics/lectures", headers=auth(faculty), json={
        "offering_id": offering, "local_date": day, "start_time": "10:00", "reason": "Secure test"})
    assert planned.status_code == 200
    started = client.post(f"/academics/lectures/{planned.json()['id']}/start", headers=auth(faculty))
    assert started.status_code == 200, started.text
    session = started.json()
    sid = session["session_id"]
    key = Ed25519PrivateKey.generate()
    assert client.post(f"/sessions/{sid}/gatt-key", headers=auth(faculty), json={
        "algorithm": "Ed25519", "public_key": b64url(key.public_key().public_bytes_raw())}).status_code == 200
    qr = client.get(f"/sessions/{sid}/qr", headers=auth(faculty)).json()["qr_token"]
    assert client.post(f"/sessions/{sid}/proximity-challenges", headers=auth(other), json={"qr_token": qr}).status_code == 403
    challenge = client.post(f"/sessions/{sid}/proximity-challenges", headers=auth(student), json={"qr_token": qr})
    assert challenge.status_code == 200, challenge.text
    body = dict(qr_token=qr, ble_id=session["ble_id"], ble_challenge="server-issued-challenge",
                challenge_id=challenge.json()["challenge_id"],
                ble_signature=b64url(key.sign(unb64url(challenge.json()["challenge"]))), protocol_version=1)
    assert client.post("/attendance/verify", headers=auth(student), json=body).status_code == 200
    assert client.post("/attendance/verify", headers=auth(student), json=body).status_code == 409
    assert client.post(f"/sessions/{sid}/close", headers=auth(faculty)).status_code == 200
