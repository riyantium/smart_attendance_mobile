"""Administrative bootstrap commands.

Passwords are always read interactively and are never accepted as command-line
arguments, so they do not end up in PowerShell history or process listings.
"""
import argparse
import getpass
import sys
from datetime import datetime, timezone

from sqlalchemy import func, select, update

from .config import get_settings
from .db import create_database
from .models import RefreshToken, User
from .security import hash_password, normalize_identifier, random_id


def utc_now() -> datetime:
    return datetime.now(timezone.utc).replace(tzinfo=None)


def _password() -> str:
    first = getpass.getpass("Password: ")
    second = getpass.getpass("Confirm password: ")
    if len(first) < 8 or first != second:
        raise SystemExit("Passwords must match and contain at least 8 characters.")
    return first


def _find_user(db, identifier: str) -> User | None:
    normalized = normalize_identifier(identifier)
    return db.scalar(
        select(User).where(
            (func.lower(User.username) == normalized)
            | (func.lower(User.email) == normalized)
            | (User.id == identifier)
        )
    )


def create_admin(args: argparse.Namespace) -> None:
    settings = get_settings()
    _, factory = create_database(settings, create_tables=False)
    with factory() as db:
        username = normalize_identifier(args.username)
        email = normalize_identifier(args.email) if args.email else None
        if db.scalar(select(User.id).where(func.lower(User.username) == username)):
            raise SystemExit("That username already exists.")
        if email and db.scalar(select(User.id).where(func.lower(User.email) == email)):
            raise SystemExit("That email already exists.")
        now = utc_now()
        db.add(User(
            id=random_id("user"),
            name=args.name,
            username=username,
            email=email,
            role="admin",
            active=True,
            password_hash=hash_password(_password()),
            created_at=now,
            updated_at=now,
            failed_login_attempts=0,
        ))
        db.commit()
    print(f"Administrator '{username}' created.")


def set_password(args: argparse.Namespace) -> None:
    settings = get_settings()
    _, factory = create_database(settings, create_tables=False)
    with factory() as db:
        user = _find_user(db, args.identifier)
        if not user:
            raise SystemExit("User not found.")
        user.password_hash = hash_password(_password())
        user.failed_login_attempts = 0
        user.locked_until = None
        user.updated_at = utc_now()
        db.execute(update(RefreshToken).where(
            RefreshToken.user_id == user.id, RefreshToken.revoked_at.is_(None)
        ).values(revoked_at=utc_now()))
        db.commit()
    print(f"Password updated for '{args.identifier}'.")


def list_accounts(_args: argparse.Namespace) -> None:
    _, factory = create_database(get_settings(), create_tables=False)
    with factory() as db:
        for user in db.scalars(select(User).order_by(User.id)):
            print(f"{user.id}  {user.role}  active={user.active}  password_set={bool(user.password_hash)}")


def main() -> int:
    parser = argparse.ArgumentParser(description="Smart Attendance administrator setup")
    subparsers = parser.add_subparsers(dest="command", required=True)
    create = subparsers.add_parser("create-admin", help="Create the first administrator")
    create.add_argument("--username", required=True)
    create.add_argument("--name", required=True)
    create.add_argument("--email")
    create.set_defaults(function=create_admin)
    password = subparsers.add_parser("set-password", help="Set a password for an existing user")
    password.add_argument("--identifier", required=True, help="User ID, username or email")
    password.set_defaults(function=set_password)
    listing = subparsers.add_parser("list-accounts", help="List IDs and password status without hashes")
    listing.set_defaults(function=list_accounts)
    args = parser.parse_args()
    try:
        args.function(args)
    except KeyboardInterrupt:
        print("Cancelled.", file=sys.stderr)
        return 130
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

