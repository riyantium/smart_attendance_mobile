from datetime import datetime, timedelta, timezone
from typing import Annotated, Callable
import uuid
import base64
import json
import logging
import time

from fastapi import Depends, FastAPI, Header, HTTPException, Request, Query
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse
from sqlalchemy import func, select, text, update
from sqlalchemy.exc import IntegrityError, SQLAlchemyError
from sqlalchemy.orm import Session

from .config import Settings, get_settings
from .db import create_database
from . import academic_service
from .academic_api import router as academic_router
from .models import (
    AttendanceRecord,
    AttendanceSession,
    AuditLog,
    FallbackCode,
    LoginAttempt,
    ProximityChallenge,
    RefreshToken,
    RevokedAccessToken,
    User,
)
from .schemas import (
    AttendanceResponse,
    CodeVerifyRequest,
    FallbackDecisionRequest,
    FallbackRequest,
    CreateUserRequest,
    DemoLoginRequest,
    LoginRequest,
    LoginResponse,
    LogoutRequest,
    QRResponse,
    RefreshRequest,
    SessionResponse,
    StartSessionRequest,
    UpdateUserRequest,
    UserResponse,
    VerifyRequest,
    GattKeyRequest,
    ProximityChallengeRequest,
    ProximityChallengeResponse,
    row_to_attendance,
    timestamp,
)
from .security import (
    b64url,
    canonical_challenge,
    decode_token,
    digest_code,
    hash_password,
    issue_payload,
    issue_token,
    new_refresh_token,
    normalize_identifier,
    random_id,
    refresh_token_hash,
    sha256_text,
    unb64url,
    verify_password,
)

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey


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
    now = utc_now()
    demo_users = {
        "faculty-1": ("Demo Faculty", "faculty-1@example.invalid", "faculty"),
        "admin-1": ("Demo Admin", "admin-1@example.invalid", "admin"),
        "student-1": ("Aarav Patil", "student-1@example.invalid", "student"),
        "student-2": ("Sneha Kulkarni", "student-2@example.invalid", "student"),
        "student-3": ("Rohan Deshmukh", "student-3@example.invalid", "student"),
    }
    changed = False
    for user_id, (name, email, role) in demo_users.items():
        user = db.get(User, user_id)
        if user is None:
            user = User(
                id=user_id,
                name=name,
                username=user_id,
                email=email,
                role=role,
                active=True,
                password_hash=None,
                created_at=now,
                updated_at=now,
                failed_login_attempts=0,
            )
            db.add(user)
            changed = True
    if changed:
        db.commit()


def user_response(user: User) -> UserResponse:
    return UserResponse.model_validate(user, from_attributes=True)


def issue_login_tokens(db: Session, user: User, settings: Settings) -> dict:
    now = utc_now()
    raw_refresh = new_refresh_token()
    refresh = RefreshToken(
        id=random_id("refresh"),
        user_id=user.id,
        token_hash=refresh_token_hash(raw_refresh),
        family_id=random_id("family"),
        created_at=now,
        expires_at=now + timedelta(seconds=settings.refresh_token_ttl_seconds),
    )
    db.add(refresh)
    db.commit()
    return {
        "access_token": issue_token(user, settings),
        "refresh_token": raw_refresh,
        "expires_in": settings.access_token_ttl_seconds,
        "user": user_response(user),
    }


def reset_login_attempt(db: Session, identifier: str, ip_address: str) -> None:
    attempt = db.scalar(
        select(LoginAttempt).where(
            LoginAttempt.identifier == identifier,
            LoginAttempt.ip_address == ip_address,
        )
    )
    if attempt:
        attempt.failed_count = 0
        attempt.blocked_until = None
        attempt.updated_at = utc_now()


def record_failed_login(db: Session, identifier: str, ip_address: str, settings: Settings) -> bool:
    now = utc_now()
    attempt = db.scalar(
        select(LoginAttempt).where(
            LoginAttempt.identifier == identifier,
            LoginAttempt.ip_address == ip_address,
        )
    )
    if attempt is None:
        attempt = LoginAttempt(
            identifier=identifier,
            ip_address=ip_address,
            failed_count=0,
            window_started_at=now,
            updated_at=now,
        )
        db.add(attempt)
    elif (now - attempt.window_started_at).total_seconds() >= settings.login_rate_limit_window_seconds:
        attempt.failed_count = 0
        attempt.window_started_at = now
    attempt.failed_count += 1
    attempt.updated_at = now
    if attempt.failed_count >= settings.login_rate_limit_attempts:
        attempt.blocked_until = now + timedelta(seconds=settings.login_rate_limit_block_seconds)
    db.commit()
    return attempt.blocked_until is not None and attempt.blocked_until > now


def safe_authentication_error() -> HTTPException:
    return HTTPException(status_code=401, detail="Invalid username or password")


def invalidate_fallback_codes(
    db: Session,
    session_id: str,
    student_id: str | None = None,
    status: str = "CANCELLED",
) -> int:
    query = db.query(FallbackCode).filter(
        FallbackCode.session_id == session_id,
        FallbackCode.status.in_(["ACTIVE", "PENDING_INSPECTION"]),
    )
    if student_id is not None:
        query = query.filter(FallbackCode.student_id == student_id)
    return query.update({"status": status}, synchronize_session=False)


def get_user(
    request: Request,
    authorization: Annotated[str | None, Header()] = None,
    db: Session = Depends(db_dependency),
) -> User:
    if not authorization or not authorization.lower().startswith("bearer "):
        raise HTTPException(
            status_code=401,
            detail={"code": "AUTH_REQUIRED", "message": "Authentication required."},
        )
    try:
        payload = decode_token(authorization.split(" ", 1)[1], request.app.state.settings)
    except HTTPException as error:
        raise HTTPException(
            status_code=401,
            detail={"code": "AUTH_INVALID", "message": "Authentication is invalid or expired."},
        ) from error
    if payload.get("typ") not in {None, "access"}:
        raise HTTPException(
            status_code=401,
            detail={"code": "AUTH_INVALID", "message": "Authentication is invalid or expired."},
        )
    jti = payload.get("jti")
    if jti and db.get(RevokedAccessToken, jti):
        raise HTTPException(
            status_code=401,
            detail={"code": "AUTH_REVOKED", "message": "The authenticated session was revoked."},
        )
    user = db.get(User, payload.get("sub"))
    if not user or not user.active or user.role != payload.get("role"):
        raise HTTPException(
            status_code=401,
            detail={"code": "AUTH_INACTIVE", "message": "The account is inactive."},
        )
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
        invalidate_fallback_codes(db, session.id)
        audit(db, actor, "SESSION_EXPIRED", session.id, "EXPIRED")
        db.commit()
        return True
    return session.closed_at is not None


def open_session(db: Session, session_id: str, actor: str) -> AttendanceSession:
    session = db.get(AttendanceSession, session_id)
    if not session or expire_if_needed(db, session, actor) or session.closed_at is not None:
        raise HTTPException(
            status_code=409,
            detail={
                "code": "SESSION_CLOSED_OR_EXPIRED",
                "message": "The attendance session is closed or expired.",
            },
        )
    return session


def decode_attendance_qr(token: str, settings: Settings) -> dict:
    try:
        return decode_token(token, settings)
    except HTTPException as error:
        raise HTTPException(
            status_code=400,
            detail={
                "code": "QR_INVALID_OR_EXPIRED",
                "message": "The attendance QR is invalid or expired.",
            },
        ) from error


def create_app(settings: Settings | None = None) -> FastAPI:
    settings = settings or get_settings()
    settings.validate_runtime()
    engine, factory = create_database(settings, create_tables=settings.auto_create_db)
    application = FastAPI(title="Smart Attendance API", version="1.0.0",
                          docs_url=None if settings.production else "/docs",
                          redoc_url=None if settings.production else "/redoc",
                          openapi_url=None if settings.production else "/openapi.json")
    application.state.engine = engine
    application.state.session_factory = factory
    application.state.settings = settings

    @application.middleware("http")
    async def production_guard(request: Request, call_next):
        started = time.monotonic()
        request_id = uuid.uuid4().hex
        response = None
        if settings.production:
            if request.url.path != "/health" and request.url.scheme != "https":
                response = JSONResponse(status_code=400, content={"detail": "HTTPS required"})
            elif not settings.credentials_rotated and request.url.path != "/health":
                response = JSONResponse(status_code=503, content={"detail": "Account setup is in progress"})
        if response is None:
            try:
                response = await call_next(request)
            except Exception:
                if not settings.production:
                    raise
                response = JSONResponse(status_code=500, content={"detail": "Service temporarily unavailable"})
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["X-Frame-Options"] = "DENY"
        response.headers["Cache-Control"] = "no-store"
        if settings.production and request.url.scheme == "https":
            response.headers["Strict-Transport-Security"] = "max-age=31536000"
        response.headers["X-Request-ID"] = request_id
        route = request.scope.get("route")
        logging.getLogger("uvicorn.error").info(json.dumps({
            "event": "http_request", "request_id": request_id,
            "route": getattr(route, "path", "unmatched"), "method": request.method,
            "status": response.status_code, "duration_ms": round((time.monotonic() - started) * 1000, 2),
        }))
        return response

    if settings.cors_origin_list:
        application.add_middleware(
            CORSMiddleware,
            allow_origins=settings.cors_origin_list,
            allow_credentials=False,
            allow_methods=["*"],
            allow_headers=["*"],
        )

    if settings.auto_create_db and settings.allow_demo_login:
        with factory() as db:
            seed_demo_users(db)

    @application.get("/health")
    def health():
        try:
            with engine.connect() as connection:
                connection.execute(text("SELECT 1"))
        except SQLAlchemyError:
            return JSONResponse(status_code=503, content={"ok": False})
        return {"ok": True, "service": "smart-attendance-backend", "environment": settings.app_env,
                "ble_verification_mode": settings.ble_verification_mode,
                "ready": not settings.production or settings.credentials_rotated}

    @application.get("/")
    def root() -> dict:
        return {"service": "smart-attendance-backend", "status": "ok"}

    @application.post("/auth/login", response_model=LoginResponse)
    def login(request: LoginRequest, http_request: Request, db: Session = Depends(db_dependency)):
        identifier = normalize_identifier(request.identifier)
        ip_address = http_request.client.host if http_request.client else "unknown"
        if db.get_bind().dialect.name == "postgresql":
            # Serialize attempts for this identity and client across workers.
            lock_key = int.from_bytes(bytes.fromhex(sha256_text(identifier + "\0" + ip_address))[:8], "big", signed=True)
            db.execute(select(func.pg_advisory_xact_lock(lock_key)))
        attempt = db.scalar(
            select(LoginAttempt).where(
                LoginAttempt.identifier == identifier,
                LoginAttempt.ip_address == ip_address,
            )
        )
        now = utc_now()
        if attempt and attempt.blocked_until and attempt.blocked_until > now:
            raise HTTPException(status_code=429, detail="Too many login attempts. Try again later.")
        user = db.scalar(
            select(User).where(
                (func.lower(User.username) == identifier)
                | (func.lower(User.email) == identifier)
            )
        )
        if not user or not user.active or not verify_password(request.password, user.password_hash):
            blocked = record_failed_login(db, identifier, ip_address, settings)
            if blocked:
                raise HTTPException(status_code=429, detail="Too many login attempts. Try again later.")
            raise safe_authentication_error()
        reset_login_attempt(db, identifier, ip_address)
        audit(db, user.id, "AUTH_LOGIN", user.id, "OK")
        db.commit()
        return issue_login_tokens(db, user, settings)

    @application.post("/auth/demo-login", response_model=LoginResponse)
    def demo_login(request: DemoLoginRequest, db: Session = Depends(db_dependency)):
        if not settings.allow_demo_login or settings.app_env.lower() in {"production", "prod"}:
            raise HTTPException(status_code=404, detail="Development demo login is disabled")
        user = db.scalar(select(User).where(User.id == request.user_id, User.active.is_(True)))
        if not user:
            raise safe_authentication_error()
        audit(db, user.id, "AUTH_DEMO_LOGIN", user.id, "OK")
        db.commit()
        return issue_login_tokens(db, user, settings)

    @application.post("/auth/refresh", response_model=LoginResponse)
    def refresh_access_token(request: RefreshRequest, db: Session = Depends(db_dependency)):
        now = utc_now()
        token = db.scalar(
            select(RefreshToken).where(RefreshToken.token_hash == refresh_token_hash(request.refresh_token))
        )
        if not token:
            raise HTTPException(status_code=401, detail="Invalid refresh token")
        if token.revoked_at is not None:
            db.query(RefreshToken).filter(
                RefreshToken.family_id == token.family_id,
                RefreshToken.revoked_at.is_(None),
            ).update({"revoked_at": now}, synchronize_session=False)
            audit(db, token.user_id, "AUTH_REFRESH_REUSE", token.id, "REVOKED")
            db.commit()
            raise HTTPException(status_code=401, detail="Refresh token has been revoked")
        user = db.get(User, token.user_id)
        if not user or not user.active or token.expires_at <= now:
            token.revoked_at = now
            db.commit()
            raise HTTPException(status_code=401, detail="Invalid refresh token")
        raw_refresh = new_refresh_token()
        replacement = RefreshToken(
            id=random_id("refresh"),
            user_id=user.id,
            token_hash=refresh_token_hash(raw_refresh),
            family_id=token.family_id,
            created_at=now,
            expires_at=now + timedelta(seconds=settings.refresh_token_ttl_seconds),
        )
        claimed = db.execute(
            update(RefreshToken).where(RefreshToken.id == token.id, RefreshToken.revoked_at.is_(None))
            .values(revoked_at=now, last_used_at=now, replaced_by_id=replacement.id)
            .execution_options(synchronize_session=False)
        ).rowcount
        if claimed != 1:
            db.execute(update(RefreshToken).where(
                RefreshToken.family_id == token.family_id, RefreshToken.revoked_at.is_(None)
            ).values(revoked_at=now).execution_options(synchronize_session=False))
            audit(db, user.id, "AUTH_REFRESH_REUSE", token.id, "REVOKED")
            db.commit()
            raise HTTPException(status_code=401, detail="Refresh token has been revoked")
        db.add(replacement)
        audit(db, user.id, "AUTH_REFRESH", token.id, "ROTATED")
        db.commit()
        return {
            "access_token": issue_token(user, settings),
            "refresh_token": raw_refresh,
            "expires_in": settings.access_token_ttl_seconds,
            "user": user_response(user),
        }

    @application.post("/auth/logout")
    def logout(
        request: LogoutRequest,
        http_request: Request,
        db: Session = Depends(db_dependency),
    ):
        now = utc_now()
        user_id = "anonymous"
        if request.refresh_token:
            token = db.scalar(
                select(RefreshToken).where(RefreshToken.token_hash == refresh_token_hash(request.refresh_token))
            )
            if token:
                user_id = token.user_id
                if token.revoked_at is None:
                    token.revoked_at = now
        authorization = http_request.headers.get("authorization", "")
        if authorization.lower().startswith("bearer "):
            try:
                payload = decode_token(authorization.split(" ", 1)[1], settings)
                jti = payload.get("jti")
                if jti and not db.get(RevokedAccessToken, jti):
                    db.add(RevokedAccessToken(
                        jti=jti,
                        user_id=str(payload.get("sub")),
                        expires_at=datetime.fromtimestamp(int(payload["exp"]), tz=UTC).replace(tzinfo=None),
                        revoked_at=now,
                    ))
                    user_id = str(payload.get("sub"))
            except HTTPException:
                pass
        audit(db, user_id, "AUTH_LOGOUT", user_id, "OK")
        db.commit()
        return {"status": "LOGGED_OUT"}

    @application.get("/auth/me", response_model=UserResponse)
    def current_user(user: User = Depends(get_user)):
        return user_response(user)

    @application.get("/admin/users", response_model=list[UserResponse])
    def list_users(
        _: User = Depends(require_roles("admin")),
        db: Session = Depends(db_dependency),
        search: str = Query("", max_length=100),
        limit: int = Query(100, ge=1, le=100),
        offset: int = Query(0, ge=0),
    ):
        query = select(User)
        if search:
            query = query.where(User.name.icontains(search, autoescape=True) |
                                User.username.icontains(search, autoescape=True))
        return [user_response(user) for user in db.scalars(query.order_by(User.username, User.id)
            .limit(limit).offset(offset)).all()]

    @application.post("/admin/users", response_model=UserResponse, status_code=201)
    def create_user(
        request: CreateUserRequest,
        admin: User = Depends(require_roles("admin")),
        db: Session = Depends(db_dependency),
    ):
        username = normalize_identifier(request.username)
        email = normalize_identifier(request.email) if request.email else None
        if db.scalar(select(User.id).where(func.lower(User.username) == username)):
            raise HTTPException(status_code=409, detail="Username is already in use")
        if email and db.scalar(select(User.id).where(func.lower(User.email) == email)):
            raise HTTPException(status_code=409, detail="Email is already in use")
        now = utc_now()
        user = User(
            id=random_id("user"),
            name=request.name.strip(),
            username=username,
            email=email,
            role=request.role,
            active=request.active,
            password_hash=hash_password(request.password),
            created_at=now,
            updated_at=now,
            failed_login_attempts=0,
        )
        db.add(user)
        audit(db, admin.id, "USER_CREATED", user.id, request.role)
        db.commit()
        return user_response(user)

    @application.patch("/admin/users/{user_id}", response_model=UserResponse)
    def update_user(
        user_id: str,
        request: UpdateUserRequest,
        admin: User = Depends(require_roles("admin")),
        db: Session = Depends(db_dependency),
    ):
        user = db.get(User, user_id)
        if not user:
            raise HTTPException(status_code=404, detail="User not found")
        if user.id == admin.id and (request.active is False or request.role not in {None, "admin"}):
            raise HTTPException(status_code=400, detail="An administrator cannot remove their own access")
        if request.email is not None:
            email = normalize_identifier(request.email) or None
            if email and db.scalar(select(User.id).where(func.lower(User.email) == email, User.id != user.id)):
                raise HTTPException(status_code=409, detail="Email is already in use")
            user.email = email
        if request.name is not None:
            user.name = request.name.strip()
        if request.password is not None:
            user.password_hash = hash_password(request.password)
            user.failed_login_attempts = 0
            user.locked_until = None
        if request.role is not None:
            user.role = request.role
        if request.active is not None:
            user.active = request.active
        user.updated_at = utc_now()
        audit(db, admin.id, "USER_UPDATED", user.id, "OK")
        db.commit()
        return user_response(user)

    @application.get("/sessions")
    def list_own_sessions(
        search: str | None = None,
        status: str | None = None,
        from_ts: int | None = None,
        to_ts: int | None = None,
        sort: str = "newest",
        limit: int = 100,
        offset: int = 0,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        # Read-only history: never reopen a session or expose its nonce/key.
        if status not in {None, "active", "closed", "expired"}:
            raise HTTPException(status_code=400, detail="Invalid session status filter")
        if sort not in {"newest", "oldest"}:
            raise HTTPException(status_code=400, detail="Invalid session sort")
        limit = min(max(limit, 1), 100)
        offset = max(offset, 0)
        rows = db.scalars(
            select(AttendanceSession)
            .where(AttendanceSession.faculty_id == faculty.id)
            .order_by(
                AttendanceSession.opened_at.desc() if sort == "newest" else AttendanceSession.opened_at,
                AttendanceSession.id,
            )
        ).all()
        now = epoch(utc_now())
        search_value = search.strip().lower() if search else None
        filtered = []
        for row in rows:
            row_status = "closed" if row.closed_at else (
                "expired" if epoch(row.expires_at) <= now else "active"
            )
            if status and row_status != status:
                continue
            if search_value and search_value not in row.subject.lower():
                continue
            opened = epoch(row.opened_at)
            if from_ts is not None and opened < from_ts:
                continue
            if to_ts is not None and opened > to_ts:
                continue
            filtered.append((row, row_status))
        rows = filtered[offset:offset + limit]
        return [
            {
                "session_id": row.id,
                "subject": row.subject,
                "opened_at": epoch(row.opened_at),
                "expires_at": epoch(row.expires_at),
                "closed_at": epoch(row.closed_at) if row.closed_at else None,
                "status": row_status,
            }
            for row, row_status in rows
        ]

    @application.get("/faculty/dashboard")
    def faculty_dashboard(
        faculty: User = Depends(require_roles("faculty")),
        db: Session = Depends(db_dependency),
    ):
        """Return aggregate faculty data scoped to the authenticated owner.

        All calendar boundaries use UTC. Recent sessions are deliberately
        limited and contain no BLE identifiers, QR tokens or key material.
        """
        now = utc_now()
        today_start = datetime(now.year, now.month, now.day)
        owned = AttendanceSession.faculty_id == faculty.id
        session_rows = db.scalars(
            select(AttendanceSession).where(owned)
        ).all()
        status_counts = {"active": 0, "closed": 0, "expired": 0}
        for row in session_rows:
            state = "closed" if row.closed_at else (
                "expired" if row.expires_at <= now else "active"
            )
            status_counts[state] += 1

        attendance_total, unique_students = db.execute(
            select(
                func.count(AttendanceRecord.id),
                func.count(func.distinct(AttendanceRecord.student_id)),
            )
            .join(AttendanceSession, AttendanceSession.id == AttendanceRecord.session_id)
            .where(owned)
        ).one()
        today_count = sum(
            1 for row in session_rows if row.opened_at >= today_start
        )
        pending_count = db.scalar(
            select(func.count(FallbackCode.id))
            .join(AttendanceSession, AttendanceSession.id == FallbackCode.session_id)
            .where(
                FallbackCode.faculty_id == faculty.id,
                FallbackCode.status == "PENDING_INSPECTION",
                FallbackCode.expires_at > now,
                AttendanceSession.closed_at.is_(None),
                AttendanceSession.expires_at > now,
            )
        ) or 0
        recent = db.execute(
            select(AttendanceSession, func.count(AttendanceRecord.id))
            .outerjoin(AttendanceRecord, AttendanceRecord.session_id == AttendanceSession.id)
            .where(owned)
            .group_by(AttendanceSession.id)
            .order_by(AttendanceSession.opened_at.desc(), AttendanceSession.id)
            .limit(10)
        ).all()
        return {
            "faculty_name": faculty.name,
            "total_sessions": len(session_rows),
            "sessions_today": today_count,
            "active_sessions": status_counts["active"],
            "closed_sessions": status_counts["closed"],
            "expired_sessions": status_counts["expired"],
            "attendance_records": int(attendance_total or 0),
            "unique_students": int(unique_students or 0),
            "pending_fallbacks": int(pending_count),
            "timezone": "UTC",
            "day_starts": "00:00 UTC",
            "recent_sessions": [
                {
                    "session_id": row.id,
                    "subject": row.subject,
                    "opened_at": epoch(row.opened_at),
                    "expires_at": epoch(row.expires_at),
                    "closed_at": epoch(row.closed_at) if row.closed_at else None,
                    "attendance_count": int(count),
                    "status": "closed" if row.closed_at else (
                        "expired" if row.expires_at <= now else "active"
                    ),
                }
                for row, count in recent
            ],
        }

    @application.post("/sessions/start", response_model=SessionResponse)
    def start_session(
        request: StartSessionRequest,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        existing = db.scalar(
            select(AttendanceSession)
            .where(
                AttendanceSession.faculty_id == faculty.id,
                AttendanceSession.closed_at.is_(None),
            )
            .order_by(AttendanceSession.opened_at.desc())
        )
        if existing and not expire_if_needed(db, existing, faculty.id):
            raise HTTPException(
                status_code=409,
                detail="An attendance session is already open. Close it before starting another session.",
            )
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

    @application.post("/sessions/{session_id}/gatt-key")
    def register_gatt_key(
        session_id: str,
        request: GattKeyRequest,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        if request.algorithm != "Ed25519":
            raise HTTPException(status_code=400, detail="Only Ed25519 is supported")
        try:
            raw = unb64url(request.public_key)
            if len(raw) != 32:
                raise ValueError("wrong key length")
            Ed25519PublicKey.from_public_bytes(raw)
        except (ValueError, TypeError):
            raise HTTPException(status_code=400, detail="Invalid Ed25519 public key")
        session = open_session(db, session_id, faculty.id)
        if faculty.role == "faculty" and session.faculty_id != faculty.id:
            raise HTTPException(status_code=403, detail="Session belongs to another faculty member")
        session.faculty_public_key = request.public_key
        session.gatt_key_registered_at = utc_now()
        audit(db, faculty.id, "GATT_KEY_REGISTERED", session.id, "OK")
        db.commit()
        return {"status": "REGISTERED", "algorithm": "Ed25519"}

    @application.post("/sessions/{session_id}/proximity-challenges", response_model=ProximityChallengeResponse)
    def issue_proximity_challenge(
        session_id: str,
        request: ProximityChallengeRequest,
        student: User = Depends(require_roles("student")),
        db: Session = Depends(db_dependency),
    ):
        if settings.ble_verification_mode != "secure_gatt":
            raise HTTPException(status_code=409, detail="Secure GATT mode is not enabled")
        qr = decode_attendance_qr(request.qr_token, settings)
        if qr.get("typ") != "attendance_qr" or str(qr.get("session_id")) != session_id:
            raise HTTPException(status_code=400, detail="Invalid attendance QR token")
        session = open_session(db, session_id, student.id)
        academic_service.eligible_session(db, session.id, student.id)
        if qr.get("nonce") != session.nonce or qr.get("ble_id") != session.ble_id:
            raise HTTPException(status_code=400, detail="QR does not belong to this session")
        if not session.faculty_public_key:
            raise HTTPException(status_code=409, detail="Faculty GATT key is not registered")
        issued = utc_now()
        expires = min(issued + timedelta(seconds=settings.qr_ttl_seconds), session.expires_at)
        challenge_id = random_id("challenge")
        nonce = b64url(__import__("secrets").token_bytes(24))
        protocol_version = 1
        payload = canonical_challenge(challenge_id=challenge_id, session_id=session.id,
                                      student_id=student.id, nonce=nonce,
                                      expires_at=epoch(expires), protocol_version=protocol_version)
        db.add(ProximityChallenge(
            id=challenge_id, session_id=session.id, student_id=student.id,
            challenge_digest=sha256_text(payload.decode()), nonce=nonce,
            qr_token_digest=sha256_text(request.qr_token), protocol_version=protocol_version,
            issued_at=issued, expires_at=expires,
        ))
        audit(db, student.id, "GATT_CHALLENGE_ISSUED", session.id, "OK")
        db.commit()
        return ProximityChallengeResponse(challenge_id=challenge_id, session_id=session.id,
            student_id=student.id, challenge=b64url(payload), expires_at=epoch(expires),
            protocol_version=protocol_version)

    @application.post("/attendance/verify", response_model=AttendanceResponse)
    def verify_attendance(
        request: VerifyRequest,
        student: User = Depends(require_roles("student")),
        db: Session = Depends(db_dependency),
    ):
        qr = decode_attendance_qr(request.qr_token, settings)
        if qr.get("typ") != "attendance_qr":
            raise HTTPException(status_code=400, detail="Invalid attendance QR token")
        session = open_session(db, str(qr.get("session_id")), student.id)
        academic_service.eligible_session(db, session.id, student.id)
        if qr.get("nonce") != session.nonce:
            raise HTTPException(status_code=400, detail="QR does not belong to this session")
        if request.ble_id != session.ble_id or qr.get("ble_id") != session.ble_id:
            raise HTTPException(status_code=400, detail="BLE session does not match")
        if settings.ble_verification_mode == "secure_gatt":
            if not request.challenge_id or not request.ble_signature or request.protocol_version != 1:
                raise HTTPException(status_code=400, detail="Secure GATT proof is required")
            challenge = db.get(ProximityChallenge, request.challenge_id)
            if not challenge or challenge.session_id != session.id or challenge.student_id != student.id:
                raise HTTPException(status_code=400, detail="Invalid proximity challenge")
            if challenge.used_at is not None or challenge.expires_at <= utc_now():
                raise HTTPException(status_code=409, detail="Proximity challenge expired or already used")
            if challenge.qr_token_digest != sha256_text(request.qr_token):
                raise HTTPException(status_code=400, detail="Proximity challenge is not bound to this QR")
            if not session.faculty_public_key:
                raise HTTPException(status_code=409, detail="Faculty GATT key is not registered")
            payload = canonical_challenge(challenge_id=challenge.id, session_id=session.id,
                                          student_id=student.id, nonce=challenge.nonce,
                                          expires_at=epoch(challenge.expires_at),
                                          protocol_version=challenge.protocol_version)
            try:
                Ed25519PublicKey.from_public_bytes(unb64url(session.faculty_public_key)).verify(
                    unb64url(request.ble_signature), payload)
            except (InvalidSignature, ValueError, TypeError):
                audit(db, student.id, "ATTENDANCE_VERIFY", session.id, "INVALID_GATT_SIGNATURE")
                db.commit()
                raise HTTPException(status_code=400, detail="Invalid GATT signature")
            # Claim the challenge atomically. This is deliberately separate
            # from the in-memory check above so two concurrent requests cannot
            # both consume the same server-issued proof.
            claimed_at = utc_now()
            claimed = (
                db.query(ProximityChallenge)
                .filter(
                    ProximityChallenge.id == challenge.id,
                    ProximityChallenge.used_at.is_(None),
                    ProximityChallenge.expires_at > claimed_at,
                )
                .update({ProximityChallenge.used_at: claimed_at}, synchronize_session=False)
            )
            if claimed != 1:
                db.rollback()
                raise HTTPException(status_code=409, detail="Proximity challenge expired or already used")
            method = "QR+BLE_GATT_ED25519"
            audit(db, student.id, "ATTENDANCE_VERIFY", session.id, "SECURE_GATT")
        else:
            method = "QR+BLE_DISCOVERY_PROTOTYPE"
            audit(db, student.id, "ATTENDANCE_VERIFY", session.id, "PROTOTYPE_BLE_DISCOVERY")
        try:
            db.add(
                AttendanceRecord(
                    session_id=session.id,
                    student_id=student.id,
                    method=method,
                    marked_at=utc_now(),
                )
            )
            invalidate_fallback_codes(db, session.id, student.id)
            db.commit()
        except IntegrityError as error:
            db.rollback()
            audit(db, student.id, "ATTENDANCE_VERIFY", session.id, "DUPLICATE")
            db.commit()
            raise HTTPException(status_code=409, detail="Attendance already marked") from error
        return AttendanceResponse(
            status="PRESENT", method=method, verification_mode=settings.ble_verification_mode
        )

    @application.post("/faculty-codes")
    def create_fallback(
        request: FallbackRequest,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        session = (
            db.get(AttendanceSession, request.session_id)
            if request.session_id
            else db.scalar(
                select(AttendanceSession)
                .where(AttendanceSession.closed_at.is_(None))
                .order_by(AttendanceSession.opened_at.desc())
            )
        )
        if not session or expire_if_needed(db, session, faculty.id):
            raise HTTPException(status_code=404, detail="Open session not found")
        if faculty.role == "faculty" and session.faculty_id != faculty.id:
            raise HTTPException(status_code=403, detail="Session belongs to another faculty member")
        student = db.scalar(select(User).where(User.id == request.student_id, User.role == "student", User.active.is_(True)))
        if not student:
            raise HTTPException(status_code=404, detail="Student not found")
        academic_service.eligible_session(db, session.id, student.id)
        if db.scalar(
            select(AttendanceRecord.id).where(
                AttendanceRecord.session_id == session.id,
                AttendanceRecord.student_id == student.id,
            )
        ) is not None:
            audit(db, faculty.id, "FALLBACK_CODE_CREATED", session.id, "DUPLICATE_ATTENDANCE")
            db.commit()
            raise HTTPException(status_code=409, detail="Attendance already marked")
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

    def expire_fallback(code: FallbackCode, db: Session, actor: str) -> bool:
        if code.status in {"ACTIVE", "PENDING_INSPECTION"} and code.expires_at <= utc_now():
            code.status = "EXPIRED"
            audit(db, actor, "FALLBACK_CODE_EXPIRED", code.id, "EXPIRED")
            return True
        return False

    @application.post("/faculty-codes/submit")
    def submit_fallback_by_code(
        request: CodeVerifyRequest,
        student: User = Depends(require_roles("student")),
        db: Session = Depends(db_dependency),
    ):
        now = utc_now()
        candidates = db.scalars(
            select(FallbackCode).where(FallbackCode.status == "ACTIVE")
        ).all()
        expired = False
        for candidate in candidates:
            expired = expire_fallback(candidate, db, student.id) or expired
        if expired:
            db.commit()
        candidates = [candidate for candidate in candidates if candidate.status == "ACTIVE" and candidate.expires_at > now]
        matching = next(
            (
                candidate
                for candidate in candidates
                if __import__("hmac").compare_digest(
                    candidate.code_digest,
                    digest_code(candidate.id, request.code, settings),
                )
            ),
            None,
        )
        if matching is None:
            audit(db, student.id, "FALLBACK_CODE_SUBMIT", "unknown", "REJECTED")
            db.commit()
            raise HTTPException(status_code=400, detail="Fallback code is invalid or expired")
        if matching.student_id != student.id:
            audit(db, student.id, "FALLBACK_CODE_SUBMIT", matching.id, "WRONG_STUDENT")
            db.commit()
            raise HTTPException(status_code=403, detail="Fallback code was issued for another student")
        if db.scalar(
            select(AttendanceRecord.id).where(
                AttendanceRecord.session_id == matching.session_id,
                AttendanceRecord.student_id == student.id,
            )
        ) is not None:
            matching.status = "CANCELLED"
            audit(db, student.id, "FALLBACK_CODE_SUBMIT", matching.id, "DUPLICATE_ATTENDANCE")
            db.commit()
            raise HTTPException(status_code=409, detail="Attendance already marked")
        matching.status = "PENDING_INSPECTION"
        audit(db, student.id, "FALLBACK_CODE_SUBMIT", matching.id, "PENDING_INSPECTION")
        db.commit()
        return {"status": matching.status, "message": "Faculty approval is required."}

    @application.get("/faculty-codes/pending")
    def pending_fallbacks(
        session_id: str,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        session = open_session(db, session_id, faculty.id)
        if faculty.role == "faculty" and session.faculty_id != faculty.id:
            raise HTTPException(status_code=403, detail="Session belongs to another faculty member")
        rows = db.scalars(
            select(FallbackCode).where(
                FallbackCode.session_id == session_id,
                FallbackCode.status == "PENDING_INSPECTION",
            ).order_by(FallbackCode.created_at)
        ).all()
        changed = False
        for row in rows:
            changed = expire_fallback(row, db, faculty.id) or changed
        if changed:
            db.commit()
            rows = [row for row in rows if row.status == "PENDING_INSPECTION"]
        return [
            {
                "code_id": row.id,
                "session_id": row.session_id,
                "student_id": row.student_id,
                "status": row.status,
                "created_at": epoch(row.created_at),
                "expires_at": epoch(row.expires_at),
            }
            for row in rows
        ]

    @application.post("/faculty-codes/{code_id}/verify")
    def submit_fallback(
        code_id: str,
        request: CodeVerifyRequest,
        student: User = Depends(require_roles("student")),
        db: Session = Depends(db_dependency),
    ):
        code = db.get(FallbackCode, code_id)
        if not code or code.student_id != student.id or code.status != "ACTIVE":
            raise HTTPException(status_code=400, detail="Code is invalid")
        if expire_fallback(code, db, student.id):
            db.commit()
            raise HTTPException(status_code=400, detail="Code is invalid or expired")
        if db.scalar(
            select(AttendanceRecord.id).where(
                AttendanceRecord.session_id == code.session_id,
                AttendanceRecord.student_id == student.id,
            )
        ) is not None:
            code.status = "CANCELLED"
            audit(db, student.id, "FALLBACK_CODE_VERIFY", code_id, "DUPLICATE_ATTENDANCE")
            db.commit()
            raise HTTPException(status_code=409, detail="Attendance already marked")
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
        session = open_session(db, code.session_id, faculty.id)
        academic_service.eligible_session(db, session.id, code.student_id)
        if faculty.role == "faculty" and session.faculty_id != faculty.id:
            raise HTTPException(status_code=403, detail="Session belongs to another faculty member")
        if expire_fallback(code, db, faculty.id):
            db.commit()
            raise HTTPException(status_code=409, detail="Fallback request expired")
        if db.scalar(
            select(AttendanceRecord.id).where(
                AttendanceRecord.session_id == code.session_id,
                AttendanceRecord.student_id == code.student_id,
            )
        ) is not None:
            code.status = "CANCELLED"
            audit(db, faculty.id, "FALLBACK_CODE_CONFIRM", code_id, "DUPLICATE_ATTENDANCE")
            db.commit()
            raise HTTPException(status_code=409, detail="Attendance already marked")
        try:
            db.add(AttendanceRecord(session_id=code.session_id, student_id=code.student_id, method="FACULTY_CODE", marked_at=utc_now()))
            code.status = "LOCKED"
            audit(db, faculty.id, "FALLBACK_CODE_CONFIRM", code_id, "PRESENT")
            db.commit()
        except IntegrityError as error:
            db.rollback()
            raise HTTPException(status_code=409, detail="Attendance already marked") from error
        return {"status": "PRESENT", "method": "FACULTY_CODE"}

    @application.post("/faculty-codes/{code_id}/reject")
    def reject_fallback(
        code_id: str,
        request: FallbackDecisionRequest,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        code = db.get(FallbackCode, code_id)
        if not code or code.faculty_id != faculty.id:
            raise HTTPException(status_code=404, detail="Fallback request not found")
        if code.status != "PENDING_INSPECTION":
            raise HTTPException(status_code=409, detail="Fallback request is no longer pending")
        session = open_session(db, code.session_id, faculty.id)
        if faculty.role == "faculty" and session.faculty_id != faculty.id:
            raise HTTPException(status_code=403, detail="Session belongs to another faculty member")
        if expire_fallback(code, db, faculty.id):
            db.commit()
            raise HTTPException(status_code=409, detail="Fallback request expired")
        code.status = "REJECTED"
        audit(db, faculty.id, "FALLBACK_CODE_REJECT", code.id, request.reason or "REJECTED")
        db.commit()
        return {"status": "REJECTED"}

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
            academic_service.finalize_session(db, session.id)
            invalidate_fallback_codes(db, session.id)
            audit(db, faculty.id, "SESSION_CLOSED", session.id, "OK")
            db.commit()
        return {"status": "CLOSED"}

    @application.get("/attendance/my")
    def my_attendance(
        search: str | None = None,
        method: str | None = None,
        from_ts: int | None = None,
        to_ts: int | None = None,
        sort: str = "newest",
        limit: int = 100,
        offset: int = 0,
        student: User = Depends(require_roles("student")),
        db: Session = Depends(db_dependency),
    ):
        if sort not in {"newest", "oldest"}:
            raise HTTPException(status_code=400, detail="Invalid attendance sort")
        limit = min(max(limit, 1), 100)
        offset = max(offset, 0)
        rows = db.execute(
            select(AttendanceRecord, AttendanceSession)
            .join(AttendanceSession, AttendanceSession.id == AttendanceRecord.session_id)
            .where(AttendanceRecord.student_id == student.id)
            .order_by(
                AttendanceRecord.marked_at.desc() if sort == "newest" else AttendanceRecord.marked_at,
                AttendanceRecord.id,
            )
        ).all()
        search_value = search.strip().lower() if search else None
        filtered = []
        for record, session in rows:
            if search_value and search_value not in session.subject.lower():
                continue
            if method and record.method != method:
                continue
            marked = timestamp(record.marked_at)
            if from_ts is not None and marked < from_ts:
                continue
            if to_ts is not None and marked > to_ts:
                continue
            filtered.append((record, session))
        rows = filtered[offset:offset + limit]
        return [
            {
                "session_id": record.session_id,
                "subject": session.subject,
                "method": record.method,
                "marked_at": timestamp(record.marked_at),
            }
            for record, session in rows
        ]

    @application.get("/attendance/dashboard")
    def student_dashboard(
        student: User = Depends(require_roles("student")),
        db: Session = Depends(db_dependency),
    ):
        """Return only the authenticated student's attendance summary and rows.

        Week boundaries use UTC, Monday 00:00 through the current UTC instant.
        The session count is distinct by session_id; one record is normally
        enforced per student/session by the database constraint.
        """
        rows = db.execute(
            select(AttendanceRecord, AttendanceSession)
            .join(AttendanceSession, AttendanceSession.id == AttendanceRecord.session_id)
            .where(AttendanceRecord.student_id == student.id)
            .order_by(AttendanceRecord.marked_at.desc())
        ).all()
        now = utc_now()
        week_start = datetime(now.year, now.month, now.day) - timedelta(days=now.weekday())
        distinct_sessions = {record.session_id for record, _ in rows}
        this_week = {
            record.session_id
            for record, _ in rows
            if record.marked_at >= week_start
        }
        by_subject: dict[str, int] = {}
        records = []
        for record, session in rows:
            by_subject[session.subject] = by_subject.get(session.subject, 0) + 1
            records.append({
                "session_id": record.session_id,
                "subject": session.subject,
                "method": record.method,
                "marked_at": timestamp(record.marked_at),
            })
        return {
            "student_name": student.name,
            "total_sessions": len(distinct_sessions),
            "sessions_this_week": len(this_week),
            "subject_counts": by_subject,
            "records": records,
            "timezone": "UTC",
            "week_starts": "Monday 00:00 UTC",
        }

    @application.get("/attendance/status/{session_id}")
    def attendance_status(
        session_id: str,
        student: User = Depends(require_roles("student")),
        db: Session = Depends(db_dependency),
    ):
        record = db.scalar(
            select(AttendanceRecord).where(
                AttendanceRecord.session_id == session_id,
                AttendanceRecord.student_id == student.id,
            )
        )
        return {
            "present": record is not None,
            "session_id": session_id,
            "method": record.method if record else None,
            "marked_at": timestamp(record.marked_at) if record else None,
        }

    @application.get("/attendance/{session_id}")
    def list_attendance(
        session_id: str,
        faculty: User = Depends(require_roles("faculty", "admin")),
        db: Session = Depends(db_dependency),
    ):
        session = db.get(AttendanceSession, session_id)
        if not session or (faculty.role == "faculty" and session.faculty_id != faculty.id):
            raise HTTPException(status_code=404, detail="Session not found")
        rows = db.execute(
            select(AttendanceRecord, User.name.label("student_name"))
            .join(User, User.id == AttendanceRecord.student_id)
            .where(AttendanceRecord.session_id == session_id)
            .order_by(AttendanceRecord.student_id, AttendanceRecord.id)
        ).all()
        return [
            {
                **row_to_attendance(record),
                "student_name": student_name,
            }
            for record, student_name in rows
        ]

    application.include_router(academic_router(db_dependency, require_roles, audit, settings))
    return application


app = create_app()

