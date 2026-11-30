from contextlib import contextmanager
from datetime import datetime, timezone
from uuid import uuid4

from sqlalchemy import (
    JSON, Boolean, DateTime, ForeignKey, Index, Integer, String, Text,
    UniqueConstraint, create_engine, event, text,
)
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, sessionmaker

from .config import Settings


def now():
    return datetime.now(timezone.utc)


def timestamp(value):
    if value is None:
        return None
    return value.replace(tzinfo=value.tzinfo or timezone.utc).isoformat()


def uid():
    return str(uuid4())


class Base(DeclarativeBase):
    pass


class Account(Base):
    __tablename__ = "accounts"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    username: Mapped[str] = mapped_column(String(80), unique=True)
    password_hash: Mapped[str] = mapped_column(String(200))


class LoginSession(Base):
    __tablename__ = "login_sessions"
    token_hash: Mapped[str] = mapped_column(String(64), primary_key=True)
    account_id: Mapped[str] = mapped_column(ForeignKey(Account.id), index=True)
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))


class Direction(Base):
    __tablename__ = "directions"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    name: Mapped[str] = mapped_column(String(100))
    categories: Mapped[list] = mapped_column(JSON)
    keywords: Mapped[list] = mapped_column(JSON)
    enabled: Mapped[bool] = mapped_column(Boolean, default=True)


class Paper(Base):
    __tablename__ = "papers"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    source_key: Mapped[str] = mapped_column(String(300), unique=True)
    source: Mapped[str] = mapped_column(String(16))
    direction_id: Mapped[str | None] = mapped_column(ForeignKey(Direction.id))
    revealed_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True))
    reveal_method: Mapped[str | None] = mapped_column(String(16))


class PaperVersion(Base):
    __tablename__ = "paper_versions"
    __table_args__ = (UniqueConstraint("paper_id", "version"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    paper_id: Mapped[str] = mapped_column(ForeignKey(Paper.id), index=True)
    version: Mapped[int] = mapped_column(Integer)
    title: Mapped[str] = mapped_column(Text)
    categories: Mapped[list] = mapped_column(JSON)
    authors: Mapped[list] = mapped_column(JSON)
    abstract: Mapped[str] = mapped_column(Text)
    url: Mapped[str] = mapped_column(Text)
    published_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    updated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True))
    pdf_status: Mapped[str] = mapped_column(String(16), default="none")


class Edition(Base):
    __tablename__ = "editions"
    __table_args__ = (UniqueConstraint("direction_id", "day"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    direction_id: Mapped[str] = mapped_column(ForeignKey(Direction.id))
    day: Mapped[str] = mapped_column(String(10))
    version_ids: Mapped[list] = mapped_column(JSON)


class Prediction(Base):
    __tablename__ = "predictions"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    kind: Mapped[str] = mapped_column(String(16))
    direction_id: Mapped[str | None] = mapped_column(ForeignKey(Direction.id))
    paper_version_id: Mapped[str | None] = mapped_column(ForeignKey(PaperVersion.id))
    parent_id: Mapped[str | None] = mapped_column(ForeignKey("predictions.id"))
    proposition: Mapped[str] = mapped_column(Text)
    probability: Mapped[int] = mapped_column(Integer)
    reason: Mapped[str] = mapped_column(Text)
    baseline: Mapped[str | None] = mapped_column(Text)
    conditions: Mapped[str | None] = mapped_column(Text)
    metric: Mapped[str | None] = mapped_column(Text)
    threshold: Mapped[str | None] = mapped_column(Text)
    due_on: Mapped[str | None] = mapped_column(String(10))
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=now, index=True)


class Resolution(Base):
    __tablename__ = "resolutions"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    prediction_id: Mapped[str] = mapped_column(ForeignKey(Prediction.id), index=True)
    revision: Mapped[int] = mapped_column(Integer)
    outcome: Mapped[str] = mapped_column(String(24))
    evidence: Mapped[str] = mapped_column(Text)
    evidence_url: Mapped[str | None] = mapped_column(Text)
    reflection: Mapped[str] = mapped_column(Text, default="")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=now)


class RequestKey(Base):
    __tablename__ = "request_keys"
    key: Mapped[str] = mapped_column(String(100), primary_key=True)
    fingerprint: Mapped[str] = mapped_column(String(64))
    response: Mapped[dict] = mapped_column(JSON, default=dict)


class Passage(Base):
    __tablename__ = "passages"
    __table_args__ = (Index("ix_passages_version_page", "version_id", "page"),)
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    version_id: Mapped[str] = mapped_column(ForeignKey(PaperVersion.id))
    page: Mapped[int] = mapped_column(Integer)
    body: Mapped[str] = mapped_column(Text)


class Exchange(Base):
    __tablename__ = "exchanges"
    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=uid)
    version_id: Mapped[str] = mapped_column(ForeignKey(PaperVersion.id), index=True)
    question: Mapped[str] = mapped_column(Text)
    answer: Mapped[dict] = mapped_column(JSON)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=now)


class DailyJob(Base):
    __tablename__ = "daily_jobs"
    day: Mapped[str] = mapped_column(String(10), primary_key=True)
    sync_done: Mapped[bool] = mapped_column(Boolean, default=False)
    mail_done: Mapped[bool] = mapped_column(Boolean, default=False)


def make_engine(settings: Settings):
    if settings.database_url.startswith("sqlite"):
        settings.data_dir.mkdir(parents=True, exist_ok=True)
        engine = create_engine(settings.database_url, connect_args={"timeout": 15})

        @event.listens_for(engine, "connect")
        def sqlite_settings(connection, _):
            connection.execute("PRAGMA foreign_keys=ON")
            connection.execute("PRAGMA journal_mode=WAL")

        return engine
    return create_engine(settings.database_url, pool_pre_ping=True)


class Store:
    def __init__(self, settings: Settings):
        self.engine = make_engine(settings)
        self.sessions = sessionmaker(self.engine, expire_on_commit=False)

    @contextmanager
    def session(self, write=False):
        with self.sessions() as session:
            if write and self.engine.dialect.name == "sqlite":
                session.execute(text("BEGIN IMMEDIATE"))
            elif write:
                # One account shares the write stream across devices and the worker.
                session.execute(text("SELECT pg_advisory_xact_lock(734631905)"))
            yield session
            if write:
                session.commit()
