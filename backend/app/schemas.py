from datetime import datetime, timezone
from typing import Any, Literal

from pydantic import BaseModel, Field


class LoginRequest(BaseModel):
    identifier: str = Field(min_length=1, max_length=320)
    password: str = Field(min_length=8, max_length=256)


class DemoLoginRequest(BaseModel):
    user_id: str = Field(min_length=1, max_length=100)


class RefreshRequest(BaseModel):
    refresh_token: str = Field(min_length=20, max_length=256)


class LogoutRequest(BaseModel):
    refresh_token: str | None = Field(default=None, min_length=20, max_length=256)


class UserResponse(BaseModel):
    id: str
    name: str
    username: str
    email: str | None = None
    role: str
    active: bool


class LoginResponse(BaseModel):
    access_token: str
    refresh_token: str
    expires_in: int
    user: UserResponse


class CreateUserRequest(BaseModel):
    username: str = Field(min_length=3, max_length=100, pattern=r"^[A-Za-z0-9._-]+$")
    email: str | None = Field(default=None, max_length=320)
    name: str = Field(min_length=1, max_length=200)
    password: str = Field(min_length=8, max_length=256)
    role: Literal["student", "faculty", "admin"]
    active: bool = True


class UpdateUserRequest(BaseModel):
    email: str | None = Field(default=None, max_length=320)
    name: str | None = Field(default=None, min_length=1, max_length=200)
    password: str | None = Field(default=None, min_length=8, max_length=256)
    role: Literal["student", "faculty", "admin"] | None = None
    active: bool | None = None


class StartSessionRequest(BaseModel):
    subject: str = Field(min_length=1, max_length=100)


class SessionResponse(BaseModel):
    session_id: str
    subject: str
    ble_id: str
    opened_at: int
    expires_at: int


class QRResponse(BaseModel):
    qr_token: str
    expires_at: int


class VerifyRequest(BaseModel):
    qr_token: str
    ble_id: str
    ble_challenge: str = Field(min_length=16)
    challenge_id: str | None = None
    ble_signature: str | None = None
    protocol_version: int = 1


class GattKeyRequest(BaseModel):
    algorithm: str = "Ed25519"
    public_key: str = Field(min_length=40, max_length=100)


class ProximityChallengeRequest(BaseModel):
    qr_token: str


class ProximityChallengeResponse(BaseModel):
    challenge_id: str
    session_id: str
    student_id: str
    challenge: str
    expires_at: int
    protocol_version: int


class FallbackRequest(BaseModel):
    student_id: str
    session_id: str | None = None


class CodeVerifyRequest(BaseModel):
    code: str = Field(min_length=6, max_length=6)


class FallbackDecisionRequest(BaseModel):
    reason: str | None = Field(default=None, max_length=200)


class AttendanceResponse(BaseModel):
    status: str
    method: str
    verification_mode: str | None = None


class ErrorResponse(BaseModel):
    detail: str


def timestamp(value: datetime) -> int:
    return int((value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value).timestamp())


def row_to_attendance(row: Any) -> dict[str, Any]:
    return {
        "student_id": row.student_id,
        "student_name": getattr(row, "student_name", None),
        "method": row.method,
        "marked_at": timestamp(row.marked_at),
    }

