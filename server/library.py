import re
from datetime import datetime, timedelta, timezone
from email.utils import parsedate_to_datetime
from time import monotonic, sleep
from xml.etree import ElementTree
from zoneinfo import ZoneInfo

import httpx
from sqlalchemy import func, select

from .db import Direction, Edition, Paper, PaperVersion, now, timestamp, uid
from .ledger import paper_info

SHANGHAI = ZoneInfo("Asia/Shanghai")
ARXIV_URL = "https://export.arxiv.org/api/query"
ATOM = {"a": "http://www.w3.org/2005/Atom"}


class ArxivRateLimit(Exception):
    def __init__(self, retry_at):
        self.retry_at = retry_at
        super().__init__(f"arXiv rate-limited requests until {retry_at.isoformat()}")


def rate_limit_deadline(value, current):
    if value and re.fullmatch(r"[0-9]{1,8}", value.strip()):
        return current + timedelta(seconds=max(60, int(value)))
    if value:
        try:
            return max(current + timedelta(minutes=1), parsedate_to_datetime(value).astimezone(timezone.utc))
        except (ValueError, OverflowError):
            pass
    return current + timedelta(minutes=15)


def parse_arxiv(content):
    for entry in ElementTree.fromstring(content).findall("a:entry", ATOM):
        identifier = entry.findtext("a:id", "", ATOM).split("/abs/")[-1]
        matched = re.fullmatch(r"([A-Za-z0-9./-]+)v(\d+)", identifier)
        if not matched:
            continue
        key, version = matched.groups()
        if not re.fullmatch(r"(?:\d{4}\.\d{4,5}|[a-zA-Z.-]+/\d{7})", key):
            continue
        yield dict(
            key=key,
            version=int(version),
            title=" ".join(entry.findtext("a:title", "", ATOM).split()),
            abstract=" ".join(entry.findtext("a:summary", "", ATOM).split()),
            authors=[a.text for a in entry.findall("a:author/a:name", ATOM) if a.text],
            categories=[a.get("term", "") for a in entry.findall("a:category", ATOM)],
            url=f"https://arxiv.org/abs/{key}v{version}",
            published_at=datetime.fromisoformat(entry.findtext("a:published", namespaces=ATOM)),
            updated_at=datetime.fromisoformat(entry.findtext("a:updated", namespaces=ATOM)),
        )


def rank(entries, keywords):
    scored = []
    for entry in entries:
        title, abstract = entry["title"].casefold(), entry["abstract"].casefold()
        score = sum(2 * (word in title) + (word in abstract) for word in
                    {keyword.casefold() for keyword in keywords})
        if score or not keywords:
            scored.append((score, entry))
    return [entry for _, entry in sorted(
        scored, key=lambda item: (item[0], item[1]["published_at"], item[1]["updated_at"]),
        reverse=True,
    )]


def sync_arxiv(store, today, client=None):
    with store.session() as session:
        directions = session.scalars(select(Direction).where(Direction.enabled)).all()
    total = set()
    owns_client = client is None
    client = client or httpx.Client(timeout=32, headers={"User-Agent": "PaperShuffle/0.1"})
    last = None
    try:
        for direction in directions:
            with store.session() as session:
                editions = session.scalars(select(Edition).where(
                    Edition.direction_id == direction.id
                ).order_by(Edition.day.desc()).limit(14)).all()
                if editions and editions[0].day == today:
                    total.update(editions[0].version_ids)
                    continue
                seen = {version for edition in editions for version in edition.version_ids}
            if last is not None:
                sleep(max(0, 3 - (monotonic() - last)))
            last = monotonic()
            cutoff = now() - timedelta(days=7)
            categories = " OR ".join(f"cat:{category}" for category in direction.categories)
            response = client.get(ARXIV_URL, params={
                "search_query": f"({categories}) AND lastUpdatedDate:[{cutoff:%Y%m%d%H%M} TO 300001010000]",
                "max_results": 100, "sortBy": "lastUpdatedDate", "sortOrder": "descending",
            })
            if response.status_code == 429:
                raise ArxivRateLimit(rate_limit_deadline(response.headers.get("Retry-After"), now()))
            response.raise_for_status()
            entries = list(parse_arxiv(response.content))
            if not entries and b"<title>Error" in response.content:
                raise ValueError("arXiv returned an API error")
            ordered = rank(entries, direction.keywords)
            selected = []
            with store.session(write=True) as session:
                existing_edition = session.scalar(select(Edition).where(
                    Edition.direction_id == direction.id, Edition.day == today
                ))
                if existing_edition:
                    total.update(existing_edition.version_ids)
                    continue
                for entry in ordered:
                    key = "arxiv:" + entry["key"]
                    paper = session.scalar(select(Paper).where(Paper.source_key == key))
                    existing = session.scalar(select(PaperVersion).where(
                        PaperVersion.paper_id == paper.id, PaperVersion.version == entry["version"]
                    )) if paper else None
                    if existing and existing.id in seen:
                        continue
                    if not paper:
                        paper = Paper(source_key=key, source="arxiv")
                        session.add(paper)
                        session.flush()
                    version = existing or PaperVersion(
                        paper_id=paper.id, **{k: v for k, v in entry.items() if k != "key"}
                    )
                    if not existing:
                        session.add(version)
                        session.flush()
                    selected.append(version.id)
                    seen.add(version.id)
                    if len(selected) == 5:
                        break
                if selected:
                    session.add(Edition(direction_id=direction.id, day=today, version_ids=selected))
            total.update(selected)
    finally:
        if owns_client:
            client.close()
    return len(total)


def direction_info(direction):
    return {field: getattr(direction, field) for field in (
        "id", "name", "categories", "keywords", "enabled",
    )}


def feed(session, direction_id=None):
    query = select(Direction).order_by(Direction.name)
    if direction_id:
        query = query.where(Direction.id == direction_id)
    sections = []
    for direction in session.scalars(query):
        edition = session.scalar(select(Edition).where(
            Edition.direction_id == direction.id
        ).order_by(Edition.day.desc()).limit(1))
        items = []
        if edition and direction.enabled:
            for version_id in edition.version_ids:
                version = session.get(PaperVersion, version_id)
                items.append(paper_info(session.get(Paper, version.paper_id), version, direction.id))
        sections.append({"direction": direction_info(direction), "day": edition.day if edition else None,
                         "items": items})
    query = select(Paper, PaperVersion).join(PaperVersion).where(Paper.source == "manual")
    if direction_id:
        query = query.where(Paper.direction_id == direction_id)
    manual = [paper_info(paper, version) for paper, version in session.execute(
        query.order_by(PaperVersion.published_at.desc())
    )]
    return {"sections": sections, "manual": manual}


def add_manual(session, data):
    paper = Paper(source="manual", source_key=uid(), direction_id=data.direction_id)
    session.add(paper)
    session.flush()
    published = (datetime.combine(data.published_on, datetime.min.time(), timezone.utc)
                 if data.published_on else now())
    version = PaperVersion(paper_id=paper.id, version=1, title=data.title, abstract=data.abstract,
                           url=str(data.url or ""), categories=[], authors=[],
                           published_at=published, updated_at=now())
    session.add(version)
    session.flush()
    return paper_info(paper, version)


def exchange_info(row):
    return {"id": row.id, "question": row.question, "answer": row.answer,
            "created_at": timestamp(row.created_at)}
