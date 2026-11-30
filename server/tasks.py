import logging
import smtplib
import ssl
from datetime import time as clock_time
from email.message import EmailMessage
from time import sleep

from sqlalchemy import exists, func, select

from .db import DailyJob, Edition, LoginSession, Prediction, Resolution, now
from .library import ArxivRateLimit, SHANGHAI, sync_arxiv
from .reading import process_pdf

logger = logging.getLogger(__name__)


def send_digest(settings, new_count, pending, day):
    message = EmailMessage()
    message["Subject"] = f"Paper Shuffle · {day}"
    message["From"] = settings.smtp_from
    message["To"] = settings.smtp_to
    sender_domain = settings.smtp_from.rsplit("@", 1)[-1]
    message["Message-ID"] = f"<paper-shuffle-{day}@{sender_domain}>"
    message.set_content(f"新论文：{new_count} 篇\n到期或逾期的待回填实验：{pending} 条\n")
    tls = ssl.create_default_context()
    if settings.smtp_tls == "ssl":
        with smtplib.SMTP_SSL(settings.smtp_host, settings.smtp_port, timeout=20, context=tls) as smtp:
            deliver(smtp, settings, message)
    elif settings.smtp_tls == "starttls":
        with smtplib.SMTP(settings.smtp_host, settings.smtp_port, timeout=20) as smtp:
            smtp.starttls(context=tls)
            deliver(smtp, settings, message)
    else:
        raise ValueError("SMTP_TLS must be starttls or ssl")


def deliver(smtp, settings, message):
    if settings.smtp_user:
        smtp.login(settings.smtp_user, settings.smtp_password)
    smtp.send_message(message)


def run_daily(store, settings, local_time=None):
    local_time = local_time or now().astimezone(SHANGHAI)
    if local_time.time() < clock_time(7, 30):
        return
    day = local_time.date().isoformat()
    with store.session(write=True) as session:
        job = session.get(DailyJob, day)
        if job is None:
            job = DailyJob(day=day, sync_done=False, mail_done=False)
            session.add(job)
        sync_done, mail_done = job.sync_done, job.mail_done
    if not sync_done:
        sync_arxiv(store, day)
        with store.session(write=True) as session:
            session.get(DailyJob, day).sync_done = True
            for expired in session.scalars(select(LoginSession).where(LoginSession.expires_at < now())):
                session.delete(expired)
    if not mail_done and settings.smtp_host and settings.smtp_to and settings.smtp_from:
        with store.session() as session:
            new_count = len({version_id for edition in session.scalars(
                select(Edition).where(Edition.day == day)
            ) for version_id in edition.version_ids})
            pending = session.scalar(select(func.count()).select_from(Prediction).where(
                Prediction.kind == "experiment", Prediction.due_on <= day,
                ~exists().where(Resolution.prediction_id == Prediction.id),
            ))
        send_digest(settings, new_count, pending, day)
        with store.session(write=True) as session:
            session.get(DailyJob, day).mail_done = True


def work(store, settings):
    countdown = 0
    arxiv_retry_at = now()
    while True:
        try:
            process_pdf(store, settings)
            if countdown == 0:
                countdown = 30
                if now() >= arxiv_retry_at:
                    run_daily(store, settings)
        except ArxivRateLimit as exc:
            arxiv_retry_at = exc.retry_at
            logger.warning("%s", exc)
        except Exception as exc:
            logger.warning("Background task failed: %s", type(exc).__name__)
        countdown = max(0, countdown - 1)
        sleep(2)
