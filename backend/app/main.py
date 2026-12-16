from datetime import datetime, timedelta, timezone
from typing import Annotated, Callable
import uuid

from fastapi import Depends, FastAPI, Header, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from .config import Settings, get_settings
from .db import create_database
from .models import AttendanceRecord, AttendanceSession, AuditLog, FallbackCode, User
from .schemas import (
    AttendanceResponse,
    CodeVerifyRequest,
    FallbackRequest,
    LoginRequest,
    LoginResponse,
    QRResponse,
    SessionResponse,
    StartSessionRequest,
    UserResponse,
    VerifyRequest,
    row_to_attendance,
    timestamp,
)
from .security import decode_token, digest_code, issue_payload, issue_token, random_id


UTC = timezone.utc


def utc_now() -> datetime:
    return datetime.now(UTC).replace(tzinfo=None)


def epoch(value: datetime) -> int:
    return int(value.replace(tzinfo=UTC).timestamp())


def db_dependency(request: Request):
    session: Session = request.app.state.session_factory()
    try:
        yield session
    finally:
        session.close()


def audit(db: Session, actor_id: str, action: str, target: str, result: str) -> None:
    db.add(AuditLog(actor_id=actor_id, action=action, target=target, result=result, created_at=utc_now()))


def seed_demo_users(db: Session) -> None:
    if db.scalar(select(User.id).limit(1)) is not None:
        return
    db.add_all(
        [
            User(id="faculty-1", name="Demo Faculty", role="faculty"),
            User(id="admin-1", name="Demo Admin", role="admin"),
            User(id="student-1", name="Aarav Patil", role="student"),
            User(id="student-2", name="Sneha Kulkarni", role="student"),
            User(id="student-3", name="Rohan Deshmukh", role="student"),
        ]
    )
    db.commit()


def get_user(
    request: Request,
    authorization: Annotated[str | None, Header()] = None,
    db: Session = Depends(db_dependency),
) -> User:
    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(status_code=401, detail="Bearer token required")
    payload = decode_token(authorization.split(" ", 1)[1], request.app.state.settings)
    user = db.get(User, payload.get("sub"))
    if not user or not user.active or user.role != payload.get("role"):
        raise HTTPException(status_code=401, detail="User is not active")
    return user


def require_roles(*roles: str) -> Callable:
    def dependency(user: User = Depends(get_user)) -> User:
        if user.role not in roles:
            raise HTTPException(status_code=403, detail="Insufficient role")
        return user

    return dependency


def expire_if_needed(db: Session, session: AttendanceSession, actor: str) -> bool:
    if session.closed_at is None and session.expires_at <= utc_now():
        session.closed_at = utc_now()
        audit(db, actor, "SESSION_EXPIRED", session.id, "EXPIRED")
        db.commit()
        return True
    return session.closed_at is not None


def open_session(db: Session, session_id: str, actor: str) -> AttendanceSession:
    session = db.get(AttendanceSession, session_id)
    if not session or expire_if_needed(db, session, actor) or session.closed_at is not None:
        raise HTTPException(status_code=404, detail="Open session not found")
    return session


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or get_settings()
    settings.validate_runtime()
    engine, factory = create_database(settings, create_tables=settings.auto_create_db)
    application = FastAPI(title="Smart Attendance API", version="1.0.0")
    application.state.engine = engine
    application.state.session_factory = factory
    application.state.settings = settings

    if settings.cors_origin_list:
        application.add_middleware(
            CORSMiddleware,
            allow_origins=settings.cors_origin_list,
            allow_credentials=False,
            allow_methods=["*"],
            allow_headers=["*"],
        )

    with factory() as db:
        seed_demo_users(db)

    @application.get("/health")
    def health() -> dict:
        return {"ok": True, "service": "smart-attendance-backend", "environment": settings.app_env}

    @application.get("/")
    def root() -> dict:
        return {"service": "smart-attendance-backend", "status": "ok"}

    @application.post("/auth/demo-login", response_model=LoginResponse)
    def demo_login(request: LoginRequest, db: Session = Depends(db_dependency)):
        user = db.scalar(select(User).where(User.id == request.user_id, User.active.is_(True)))
        if not user:
            raise HTTPException(status_code=401, detail="Unknown demo user")
        return {"access_token": issue_token(user, settings), "user": UserResponse.model_validate(user, from_attributes=True)}

    @application.post("/sessions/start", response_model=SessionResponse)
    def start_session(
        request: StartSessionRequest,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        opened = utc_now()
        session = AttendanceSession(
            id=random_id("sess"),
            subject=request.subject,
            faculty_id=faculty.id,
            nonce=random_id("nonce"),
            ble_id=str(uuid.uuid4()),
            opened_at=opened,
            expires_at=opened + timedelta(seconds=settings.session_ttl_seconds),
        )
        db.add(session)
        audit(db, faculty.id, "SESSION_STARTED", session.id, "OK")
        db.commit()
        return SessionResponse(
            session_id=session.id,
            subject=session.subject,
            ble_id=session.ble_id,
            opened_at=epoch(session.opened_at),
            expires_at=epoch(session.expires_at),
        )

    @application.get("/sessions/{session_id}/qr", response_model=QRResponse)
    def get_qr(
        session_id: str,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        session = open_session(db, session_id, faculty.id)
        if faculty.role == "faculty" and session.faculty_id != faculty.id:
            raise HTTPException(status_code=403, detail="Session belongs to another faculty member")
        expires = min(utc_now() + timedelta(seconds=settings.qr_ttl_seconds), session.expires_at)
        payload = {
            "typ": "attendance_qr",
            "session_id": session.id,
            "nonce": session.nonce,
            "ble_id": session.ble_id,
            "iat": int(utc_now().replace(tzinfo=UTC).timestamp()),
            "exp": int(expires.replace(tzinfo=UTC).timestamp()),
        }
        return QRResponse(qr_token=issue_payload(payload, settings), expires_at=payload["exp"])

    @application.post("/attendance/verify", response_model=AttendanceResponse)
    def verify_attendance(
        request: VerifyRequest,
        student: User = Depends(require_roles("student")),
        db: Session = Depends(db_dependency),
    ):
        if settings.ble_verification_mode != "prototype":
            raise HTTPException(status_code=503, detail="Secure GATT verification is not implemented")
        qr = decode_token(request.qr_token, settings)
        if qr.get("typ") != "attendance_qr":
            raise HTTPException(status_code=400, detail="Invalid attendance QR token")
        session = open_session(db, str(qr.get("session_id")), student.id)
        if qr.get("nonce") != session.nonce:
            raise HTTPException(status_code=400, detail="QR does not belong to this session")
        if request.ble_id != session.ble_id or qr.get("ble_id") != session.ble_id:
            raise HTTPException(status_code=400, detail="BLE session does not match")
        # This phase deliberately accepts only a development placeholder. It
        # must be replaced by a server-issued GATT challenge before production.
        audit(db, student.id, "ATTENDANCE_VERIFY", session.id, "PROTOTYPE_BLE_DISCOVERY")
        try:
            db.add(
                AttendanceRecord(
                    session_id=session.id,
                    student_id=student.id,
                    method="QR+BLE_DISCOVERY_PROTOTYPE",
                    marked_at=utc_now(),
                )
            )
            db.commit()
        except IntegrityError as error:
            db.rollback()
            audit(db, student.id, "ATTENDANCE_VERIFY", session.id, "DUPLICATE")
            db.commit()
            raise HTTPException(status_code=409, detail="Attendance already marked") from error
        return AttendanceResponse(
            status="PRESENT", method="QR+BLE_DISCOVERY_PROTOTYPE", verification_mode="prototype"
        )

    @application.post("/faculty-codes")
    def create_fallback(
        request: FallbackRequest,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        session = db.scalar(
            select(AttendanceSession)
            .where(AttendanceSession.closed_at.is_(None))
            .order_by(AttendanceSession.opened_at.desc())
        )
        if not session or expire_if_needed(db, session, faculty.id):
            raise HTTPException(status_code=404, detail="Open session not found")
        student = db.scalar(select(User).where(User.id == request.student_id, User.role == "student", User.active.is_(True)))
        if not student:
            raise HTTPException(status_code=404, detail="Student not found")
        code = f"{__import__('secrets').randbelow(900000) + 100000}"
        code_id = random_id("code")
        created = utc_now()
        db.query(FallbackCode).filter(
            FallbackCode.session_id == session.id,
            FallbackCode.student_id == student.id,
            FallbackCode.status == "ACTIVE",
        ).update({"status": "CANCELLED"})
        db.add(
            FallbackCode(
                id=code_id,
                session_id=session.id,
                student_id=student.id,
                faculty_id=faculty.id,
                code_digest=digest_code(code_id, code, settings),
                status="ACTIVE",
                created_at=created,
                expires_at=created + timedelta(seconds=settings.fallback_ttl_seconds),
            )
        )
        audit(db, faculty.id, "FALLBACK_CODE_CREATED", code_id, "ACTIVE")
        db.commit()
        return {"code_id": code_id, "student_id": student.id, "code": code, "expires_at": epoch(created + timedelta(seconds=settings.fallback_ttl_seconds))}

    @application.post("/faculty-codes/{code_id}/verify")
    def submit_fallback(
        code_id: str,
        request: CodeVerifyRequest,
        student: User = Depends(require_roles("student")),
        db: Session = Depends(db_dependency),
    ):
        code = db.get(FallbackCode, code_id)
        if not code or code.student_id != student.id or code.status != "ACTIVE" or code.expires_at <= utc_now():
            raise HTTPException(status_code=400, detail="Code is invalid")
        if not __import__("hmac").compare_digest(code.code_digest, digest_code(code_id, request.code, settings)):
            code.attempts += 1
            if code.attempts >= 5:
                code.status = "SECURITY_LOCKED"
            audit(db, student.id, "FALLBACK_CODE_VERIFY", code_id, "REJECTED")
            db.commit()
            raise HTTPException(status_code=429 if code.status == "SECURITY_LOCKED" else 400, detail="Invalid code")
        code.status = "PENDING_INSPECTION"
        audit(db, student.id, "FALLBACK_CODE_VERIFY", code_id, "PENDING_INSPECTION")
        db.commit()
        return {"status": "PENDING_INSPECTION", "message": "Faculty must verify the student and confirm attendance."}

    @application.post("/faculty-codes/{code_id}/confirm")
    def confirm_fallback(
        code_id: str,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        code = db.get(FallbackCode, code_id)
        if not code or code.faculty_id != faculty.id or code.status != "PENDING_INSPECTION":
            raise HTTPException(status_code=400, detail="Code is not awaiting inspection")
        try:
            db.add(AttendanceRecord(session_id=code.session_id, student_id=code.student_id, method="FACULTY_CODE", marked_at=utc_now()))
            code.status = "LOCKED"
            audit(db, faculty.id, "FALLBACK_CODE_CONFIRM", code_id, "PRESENT")
            db.commit()
        except IntegrityError as error:
            db.rollback()
            raise HTTPException(status_code=409, detail="Attendance already marked") from error
        return {"status": "PRESENT", "method": "FACULTY_CODE"}

    @application.post("/sessions/{session_id}/close")
    def close_session(
        session_id: str,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        session = db.get(AttendanceSession, session_id)
        if not session or (faculty.role == "faculty" and session.faculty_id != faculty.id):
            raise HTTPException(status_code=404, detail="Session not found")
        if session.closed_at is None:
            session.closed_at = utc_now()
            audit(db, faculty.id, "SESSION_CLOSED", session.id, "OK")
            db.commit()
        return {"status": "CLOSED"}

    @application.get("/attendance/{session_id}")
    def list_attendance(
        session_id: str,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        session = db.get(AttendanceSession, session_id)
        if not session or (faculty.role == "faculty" and session.faculty_id != faculty.id):
            raise HTTPException(status_code=404, detail="Session not found")
        rows = db.scalars(select(AttendanceRecord).where(AttendanceRecord.session_id == session_id).order_by(AttendanceRecord.student_id)).all()
        return [row_to_attendance(row) for row in rows]

    return application


app = create_app()
