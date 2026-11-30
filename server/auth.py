import hashlib
import hmac
import secrets
from datetime import timedelta

from fastapi import HTTPException, Request
from sqlalchemy import select

from .db import Account, LoginSession, now


def password_hash(password, salt=None):
    salt = salt or secrets.token_hex(16)
    digest = hashlib.scrypt(password.encode(), salt=bytes.fromhex(salt), n=16384, r=8, p=1)
    return f"{salt}:{digest.hex()}"


def check_password(password, original):
    return hmac.compare_digest(password_hash(password, original.split(":")[0]), original)


def token_hash(token):
    return hashlib.sha256(token.encode()).hexdigest()


def authenticate(session, request: Request):
    scheme, _, token = request.headers.get("Authorization", "").partition(" ")
    if scheme.lower() == "bearer" and 30 <= len(token) <= 100:
        login = session.scalar(select(LoginSession).where(
            LoginSession.token_hash == token_hash(token), LoginSession.expires_at > now()
        ))
        if login:
            return login
    raise HTTPException(401, "请先登录", headers={"WWW-Authenticate": "Bearer"})


def login(session, username, password):
    account = session.scalar(select(Account).where(Account.username == username))
    reference = account.password_hash if account else "00" * 16 + ":" + "00" * 64
    if not check_password(password, reference) or account is None:
        raise HTTPException(401, "用户名或密码不正确")
    token = secrets.token_urlsafe(32)
    session.add(LoginSession(token_hash=token_hash(token), account_id=account.id,
                             expires_at=now() + timedelta(days=30)))
    return {"token": token, "username": account.username}
