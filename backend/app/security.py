import base64
import hashlib
import hmac
import json
import secrets
import time
from typing import Any

from fastapi import HTTPException

from .config import Settings
from .models import User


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


def issue_token(user: User, settings: Settings, ttl_seconds: int = 3600) -> str:
    payload = {"sub": user.id, "role": user.role, "exp": int(time.time()) + ttl_seconds}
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
        if int(payload["exp"]) < int(time.time()):
            raise ValueError("expired")
        return payload
    except (ValueError, KeyError, TypeError, json.JSONDecodeError, UnicodeError) as error:
        raise HTTPException(status_code=401, detail="Invalid or expired token") from error


def digest_code(code_id: str, code: str, settings: Settings) -> str:
    return hmac.new(settings.secret_key.encode(), f"{code_id}:{code}".encode(), hashlib.sha256).hexdigest()


def random_id(prefix: str) -> str:
    return f"{prefix}_{secrets.token_urlsafe(12)}"


