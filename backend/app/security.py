import base64
import hashlib
import hmac
import json
import secrets
import time
from typing import Any

from argon2 import PasswordHasher, Type
from argon2.exceptions import InvalidHashError, VerificationError, VerifyMismatchError
from fastapi import HTTPException

from .config import Settings
from .models import User


PASSWORD_HASHER = PasswordHasher(
    time_cost=3,
    memory_cost=65536,
    parallelism=4,
    hash_len=32,
    salt_len=16,
    type=Type.ID,
)


def canonical_challenge(*, challenge_id: str, session_id: str, student_id: str,
                        nonce: str, expires_at: int, protocol_version: int) -> bytes:
    payload = {
        "challenge_id": challenge_id,
        "expires_at": expires_at,
        "nonce": nonce,
        "protocol_version": protocol_version,
        "session_id": session_id,
        "student_id": student_id,
    }
    return json.dumps(payload, separators=(",", ":"), sort_keys=True).encode()


def sha256_text(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()


def b64url(value: bytes) -> str:
    return _b64(value)


def unb64url(value: str) -> bytes:
    return _unb64(value)


def _b64(value: bytes) -> str:
    return base64.urlsafe_b64encode(value).rstrip(b"=").decode()


def _unb64(value: str) -> bytes:
    return base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))


def hash_password(password: str) -> str:
    return PASSWORD_HASHER.hash(password)


def verify_password(password: str, encoded_hash: str | None) -> bool:
    if not encoded_hash:
        return False
    try:
        return PASSWORD_HASHER.verify(encoded_hash, password)
    except (VerifyMismatchError, VerificationError, InvalidHashError):
        return False


def issue_token(user: User, settings: Settings, ttl_seconds: int | None = None) -> str:
    ttl = settings.access_token_ttl_seconds if ttl_seconds is None else ttl_seconds
    now = int(time.time())
    payload = {
        "sub": user.id,
        "role": user.role,
        "iat": now,
        "exp": now + ttl,
        "jti": random_id("access"),
        "typ": "access",
    }
    return issue_payload(payload, settings)


def issue_payload(payload: dict[str, Any], settings: Settings) -> str:
    body = _b64(json.dumps(payload, separators=(",", ":"), sort_keys=True).encode())
    signature = hmac.new(settings.secret_key.encode(), body.encode(), hashlib.sha256).hexdigest()
    return f"{body}.{signature}"


def decode_token(token: str, settings: Settings) -> dict[str, Any]:
    try:
        body, signature = token.split(".", 1)
        expected = hmac.new(settings.secret_key.encode(), body.encode(), hashlib.sha256).hexdigest()
        if not hmac.compare_digest(signature, expected):
            raise ValueError("signature mismatch")
        payload = json.loads(_unb64(body))
        if int(payload["exp"]) <= int(time.time()):
            raise ValueError("expired")
        return payload
    except (ValueError, KeyError, TypeError, json.JSONDecodeError, UnicodeError) as error:
        raise HTTPException(status_code=401, detail="Invalid or expired token") from error


def digest_code(code_id: str, code: str, settings: Settings) -> str:
    return hmac.new(settings.secret_key.encode(), f"{code_id}:{code}".encode(), hashlib.sha256).hexdigest()


def random_id(prefix: str) -> str:
    return f"{prefix}_{secrets.token_urlsafe(12)}"


def new_refresh_token() -> str:
    return secrets.token_urlsafe(48)


def refresh_token_hash(token: str) -> str:
    return sha256_text(token)


def normalize_identifier(value: str) -> str:
    return value.strip().casefold()



