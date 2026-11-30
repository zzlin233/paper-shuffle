import argparse
import getpass
import logging
import os

from alembic import command
from alembic.config import Config
from sqlalchemy import select

from .auth import password_hash
from .config import Settings
from .db import Account, LoginSession, Store, now
from .library import ArxivRateLimit, SHANGHAI, sync_arxiv
from .tasks import work


def add_account(store, username, password, replace=False):
    if not 0 < len(username) <= 80 or not 12 <= len(password) <= 512:
        raise SystemExit("Provide a username and a password of 12 to 512 characters.")
    with store.session(write=True) as session:
        account = session.scalar(select(Account))
        if account and not replace:
            raise SystemExit("An account already exists. Use --replace to reset its password.")
        if not account:
            session.add(Account(username=username, password_hash=password_hash(password)))
        else:
            account.username = username
            account.password_hash = password_hash(password)
            for login in session.scalars(select(LoginSession)):
                session.delete(login)


def main():
    parser = argparse.ArgumentParser(prog="paper-shuffle")
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("migrate")
    create = commands.add_parser("account")
    create.add_argument("username")
    create.add_argument("--replace", action="store_true")
    commands.add_parser("worker")
    commands.add_parser("sync")
    commands.add_parser("demo")
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO)
    settings = Settings()
    store = Store(settings)
    if args.command == "migrate":
        command.upgrade(Config("alembic.ini"), "head")
    elif args.command == "account":
        password = os.getenv("PAPER_SHUFFLE_ACCOUNT_PASSWORD") or getpass.getpass("Password: ")
        add_account(store, args.username.strip(), password, args.replace)
    elif args.command == "worker":
        work(store, settings)
    elif args.command == "sync":
        day = now().astimezone(SHANGHAI).date().isoformat()
        try:
            count = sync_arxiv(store, day)
        except ArxivRateLimit as exc:
            raise SystemExit(str(exc)) from None
        print(f"Today's edition: {count} papers")
    elif args.command == "demo":
        from .demo import seed_demo
        seed_demo(store)


if __name__ == "__main__":
    main()
