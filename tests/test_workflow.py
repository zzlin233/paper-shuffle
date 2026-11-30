import json
import os
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta
from uuid import uuid4

import httpx
import pytest
from fastapi.testclient import TestClient
from sqlalchemy import create_engine, select, text

from server.app import create_app
from server.auth import password_hash
from server.config import Settings
from server.db import Account, Base, Direction, Edition, Paper, PaperVersion, Prediction, Store, now
from server.library import ArxivRateLimit, SHANGHAI, rate_limit_deadline, sync_arxiv
from server.reading import ask_paper, process_pdf
from server.tasks import run_daily


@pytest.fixture()
def harness(tmp_path):
    database = os.getenv("TEST_POSTGRES_URL")
    if database:
        engine = create_engine(database)
        schema = "test_" + uuid4().hex
        with engine.begin() as connection:
            connection.execute(text(f"CREATE SCHEMA {schema}"))
        database += ("&" if "?" in database else "?") + f"options=-csearch_path%3D{schema}"
    settings = Settings(data_dir=tmp_path, database_url=database or f"sqlite:///{tmp_path / 'test.db'}",
                        llm_url="https://model.invalid/v1", llm_model="test",
                        smtp_host="", smtp_from="", smtp_to="")
    store = Store(settings)
    Base.metadata.create_all(store.engine)
    with store.session(write=True) as session:
        session.add(Account(username="researcher", password_hash=password_hash("long-password")))
    with TestClient(create_app(settings, store)) as client:
        response = client.post("/v1/session", json={"username": "researcher", "password": "long-password"})
        assert response.status_code == 200
        client.headers["Authorization"] = "Bearer " + response.json()["token"]
        yield client, store, settings
    store.engine.dispose()
    if database:
        with engine.begin() as connection:
            connection.execute(text(f"DROP SCHEMA {schema} CASCADE"))
        engine.dispose()


def paper(client):
    return client.post("/v1/papers", json={
        "title": "A practical trial", "abstract": "We measured an improvement.",
        "url": "https://example.org/paper",
    }).json()["id"]


def prediction(version, probability=80):
    return {"kind": "reading", "paper_version_id": version, "proposition": "X raises accuracy",
            "probability": probability, "reason": "The baseline is weak"}


def test_reveal_is_atomic_version_pinned_and_idempotent(harness):
    client, store, _ = harness
    version = paper(client)
    path = f"/v1/papers/{version}"
    assert "abstract" not in client.get(path).json()
    assert "url" not in client.get("/v1/feed").json()["manual"][0]
    assert client.get(f"{path}/chat").status_code == 403
    assert client.get(f"{path}/predictions").status_code == 403
    assert client.get(f"{path}/pdf").status_code == 403
    assert client.post(f"{path}/pdf", files={"file": ("a.pdf", b"%PDF-")}).status_code == 403
    assert client.post(f"{path}/chat", json={"question": "What improved?"}).status_code == 403
    headers = {"Idempotency-Key": "same-save"}
    saved = client.post("/v1/predictions", json=prediction(version), headers=headers).json()
    assert client.post("/v1/predictions", json=prediction(version), headers=headers).json() == saved
    assert client.post("/v1/predictions", json=prediction(version, 90), headers=headers).status_code == 409
    with store.session(write=True) as session:
        old = session.get(PaperVersion, version)
        new = PaperVersion(paper_id=old.paper_id, version=2, title="New title", categories=[],
                           authors=[], abstract="The updated summary", url="", published_at=now(),
                           updated_at=now())
        session.add(new)
        session.flush()
    assert client.post("/v1/predictions", json=prediction(new.id)).status_code == 409
    assert client.get(path).json()["abstract"] == "We measured an improvement."
    assert client.get(f"{path}/predictions").json() == [saved]
    assert client.get("/v1/review").json()["entries"][0]["paper_version_id"] == version


def test_simultaneous_skip_and_predict_from_two_sessions(harness):
    client, _, _ = harness
    version = paper(client)
    token = client.post("/v1/session", json={
        "username": "researcher", "password": "long-password",
    }).json()["token"]
    with ThreadPoolExecutor(2) as pool:
        submit = pool.submit(client.post, "/v1/predictions", json=prediction(version))
        skip = pool.submit(client.post, f"/v1/papers/{version}/reveal",
                           headers={"Authorization": f"Bearer {token}"})
        assert skip.result().status_code == 200
        status = submit.result().status_code
    info = client.get(f"/v1/papers/{version}").json()
    entries = client.get("/v1/review").json()["entries"]
    if status == 201:
        assert len(entries) == 1 and info["reveal_method"] == "predicted"
    else:
        assert status == 409 and entries == [] and info["reveal_method"] == "already_read"


def test_resolution_changes_history_and_excludes_unknown_outcomes(harness):
    client, store, _ = harness
    version = paper(client)
    reading = client.post("/v1/predictions", json=prediction(version)).json()
    reading_path = f"/v1/predictions/{reading['id']}/resolutions"
    assert client.post(reading_path, json={"outcome": "insufficient", "evidence": "Table 3 lacks control"}).status_code == 201
    assert client.get("/v1/review").json()["scored"] == 0
    experimental = {
        **prediction(version), "kind": "experiment", "parent_id": reading["id"],
        "baseline": "A", "conditions": "same compute", "metric": "accuracy", "threshold": "+2 pp",
        "due_on": "2030-01-01",
    }
    child = client.post("/v1/predictions", json=experimental).json()
    assert child["parent_id"] == reading["id"] and child["paper_version_id"] == version
    resolve_url = f"/v1/predictions/{child['id']}/resolutions"
    assert client.post(resolve_url, json={"outcome": "no", "evidence": "0.1 pp"}).status_code == 422
    evidence = {"evidence": "0.1 pp", "evidence_url": "https://example.org/runs/1"}
    for verdict in ["yes", "no"]:
        assert client.post(resolve_url, json={**evidence, "outcome": verdict}).status_code == 201
    summary = client.get("/v1/review").json()
    assert summary["brier"] == 0.64 and summary["scored"] == 1 and summary["pending"] == 0
    assert [item["id"] for item in summary["misses"]] == [child["id"]]
    assert [row["revision"] for row in summary["entries"][0]["resolutions"]] == [1, 2]
    with store.session(write=True) as session:
        session.get(Prediction, child["id"]).created_at = now() - timedelta(days=91)
    assert client.get("/v1/review").json()["scored"] == 0
    assert len(client.get("/v1/export").json()["predictions"]) == 2
    assert "Table 3 lacks control" in client.get("/v1/export?format=csv").text


def sample_pdf():
    from io import BytesIO

    from pypdf import PdfWriter
    from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject

    writer = PdfWriter()
    writer.add_blank_page(200, 200)
    page = writer.add_blank_page(200, 200)
    font = DictionaryObject({
        NameObject("/Type"): NameObject("/Font"), NameObject("/Subtype"): NameObject("/Type1"),
        NameObject("/BaseFont"): NameObject("/Helvetica"),
    })
    page[NameObject("/Resources")] = DictionaryObject({
        NameObject("/Font"): DictionaryObject({NameObject("/F1"): font}),
    })
    stream = DecodedStreamObject()
    stream.set_data(b"BT /F1 9 Tf 20 150 Td (The ablation uses a matched training budget.) Tj ET")
    page[NameObject("/Contents")] = writer._add_object(stream)
    buffer = BytesIO()
    writer.write(buffer)
    return buffer.getvalue()


def test_pdf_worker_page_grounding_and_paper_isolation(harness, monkeypatch):
    client, store, settings = harness
    version = paper(client)
    other = paper(client)
    client.post(f"/v1/papers/{version}/reveal")
    client.post(f"/v1/papers/{other}/reveal")
    path = f"/v1/papers/{version}"
    pdf = sample_pdf()
    assert client.post(f"{path}/pdf", files={"file": ("a.pdf", pdf)}).status_code == 202
    assert process_pdf(store, settings)
    assert client.get(path).json()["pdf_status"] == "ready"
    assert client.get(f"{path}/pdf").content == pdf
    assert client.get(f"/v1/papers/{other}/pdf").status_code == 404

    def model(settings, messages):
        if "Extract English" in messages[0]["content"]:
            return {"terms": ["ablation", "budget"]}
        sources = json.loads(messages[1]["content"])["sources"]
        page = next((key for key, source in sources.items() if source["page"]), None)
        return {"reported": "matched training budget", "citations": [
            {"id": page, "quote": "The ablation uses a matched training budget."},
            {"id": "unknown", "quote": "Made up content"},
        ]}

    monkeypatch.setattr("server.app.ask_paper",
                        lambda *args: ask_paper(*args, chat_provider=model))
    response = client.post(f"{path}/chat", json={"question": "消融实验如何控制训练预算？"})
    assert "event: answer" in response.text
    saved = client.get(f"{path}/chat").json()[0]["answer"]
    assert saved["citations"] == [{"page": 2, "quote": "The ablation uses a matched training budget."}]
    assert client.get(f"/v1/papers/{other}/chat").json() == []
    client.post(f"/v1/papers/{other}/chat", json={"question": "Was there an ablation?"})
    unsupported = client.get(f"/v1/papers/{other}/chat").json()[0]["answer"]
    assert unsupported["insufficient"] and not unsupported["reported"]


def atom(entries):
    return "<feed xmlns='http://www.w3.org/2005/Atom'>" + "".join(
        f"""<entry><id>https://arxiv.org/abs/2611.{index:05}v1</id>
        <title>{title}</title><summary>Reference abstract</summary>
        <published>2026-11-29T10:00:00Z</published><updated>2026-11-29T10:00:00Z</updated>
        <category term='cs.LG'/></entry>""" for index, title in entries
    ) + "</feed>"


def test_arxiv_top_five_retains_prior_edition_and_does_not_leak(harness):
    client, store, _ = harness
    direction = client.post("/v1/directions", json={
        "name": "Example direction", "categories": ["cs.LG"], "keywords": ["training"],
    }).json()
    feed = atom([(i + 1, f"training methodology {i}") for i in range(7)])
    with httpx.Client(transport=httpx.MockTransport(
        lambda request: httpx.Response(200, text=feed),
    )) as arxiv:
        assert sync_arxiv(store, "2026-11-29", arxiv) == 5
    with httpx.Client(transport=httpx.MockTransport(
        lambda request: httpx.Response(200, text=atom([])),
    )) as empty:
        assert sync_arxiv(store, "2026-11-30", empty) == 0
    with httpx.Client(transport=httpx.MockTransport(
        lambda request: httpx.Response(429, headers={"Retry-After": "1200"}),
    )) as limited:
        with pytest.raises(ArxivRateLimit) as error:
            sync_arxiv(store, "2026-11-30", limited)
        assert error.value.retry_at >= now() + timedelta(minutes=19)
    section = client.get("/v1/feed", params={"direction_id": direction["id"]}).json()["sections"][0]
    assert len(section["items"]) == 5 and section["day"] == "2026-11-29"
    assert all("abstract" not in item and "url" not in item for item in section["items"])


def test_arxiv_retry_after_supports_http_dates_and_missing_header():
    current = datetime.fromisoformat("2026-11-30T00:00:00+00:00")
    assert rate_limit_deadline(None, current) == current + timedelta(minutes=15)
    assert rate_limit_deadline("Mon, 30 Nov 2026 00:45:00 GMT", current) == current + timedelta(minutes=45)


def test_digest_has_no_paper_metadata_and_sends_once(harness, monkeypatch):
    _, store, settings = harness
    from dataclasses import replace

    settings = replace(settings, smtp_host="smtp.test", smtp_from="ops@example.org", smtp_to="me@example.org")
    sent = []
    monkeypatch.setattr("server.tasks.send_digest", lambda _, count, pending, day: sent.append((count, pending, day)))
    first = datetime(2026, 11, 30, 7, 29, tzinfo=SHANGHAI)
    monkeypatch.setattr("server.tasks.sync_arxiv", lambda *args: 0)
    run_daily(store, settings, first)
    assert sent == []
    with store.session(write=True) as session:
        direction = Direction(name="Research", categories=["cs.LG"], keywords=[])
        session.add(direction)
        session.flush()
        session.add(Edition(direction_id=direction.id, day="2026-11-30", version_ids=["paper-id"]))
        session.add(Prediction(kind="experiment", proposition="X", probability=80, reason="Y",
                               due_on="2026-11-30"))
    run_daily(store, settings, first + timedelta(minutes=1))
    run_daily(store, settings, first + timedelta(minutes=2))
    assert sent == [(1, 1, "2026-11-30")]
