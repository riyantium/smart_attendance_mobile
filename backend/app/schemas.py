from datetime import datetime
from typing import Any

from pydantic import BaseModel, Field


class LoginRequest(BaseModel):
    user_id: str


class UserResponse(BaseModel):
    id: str
    name: str
    role: str
    active: bool


class LoginResponse(BaseModel):
    access_token: str
    user: UserResponse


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
    return int(value.timestamp())


def row_to_attendance(row: Any) -> dict[str, Any]:
    return {
        "student_id": row.student_id,
        "method": row.method,
        "marked_at": timestamp(row.marked_at),
    }
