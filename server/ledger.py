import csv
import hashlib
import io
import json
from datetime import timedelta

from fastapi import HTTPException
from sqlalchemy import select

from .db import (
    Direction, Paper, PaperVersion, Prediction, RequestKey, Resolution, now, timestamp,
)


def get_or_404(session, model, key):
    result = session.get(model, key) if key else None
    if result is None:
        raise HTTPException(404, "记录不存在")
    return result


def once(session, request, operation, payload, action):
    key = request.headers.get("Idempotency-Key")
    if not key:
        return action()
    if len(key) > 100:
        raise HTTPException(400, "无效的重试标识")
    content = json.dumps([operation, payload], sort_keys=True, ensure_ascii=False)
    fingerprint = hashlib.sha256(content.encode()).hexdigest()
    previous = session.get(RequestKey, key)
    if previous:
        if previous.fingerprint != fingerprint:
            raise HTTPException(409, "重试标识已被其他操作使用")
        return previous.response
    result = action()
    session.add(RequestKey(key=key, fingerprint=fingerprint, response=result))
    return result


def paper_info(paper: Paper, version: PaperVersion, direction_id=None):
    result = {
        "id": version.id, "paper_id": paper.id, "version": version.version,
        "title": version.title, "categories": version.categories,
        "published_at": timestamp(version.published_at), "source": paper.source,
        "revealed": paper.revealed_at is not None, "reveal_method": paper.reveal_method,
        "direction_id": direction_id or paper.direction_id,
    }
    if paper.revealed_at:
        result.update(abstract=version.abstract, url=version.url, authors=version.authors,
                      pdf_status=version.pdf_status, revealed_at=timestamp(paper.revealed_at))
    return result


def load_version(session, version_id, revealed_only=False):
    version = get_or_404(session, PaperVersion, version_id)
    paper = get_or_404(session, Paper, version.paper_id)
    if revealed_only and not paper.revealed_at:
        raise HTTPException(403, "请先揭晓论文")
    return paper, version


def resolution_info(row):
    return {
        "id": row.id, "revision": row.revision, "outcome": row.outcome,
        "evidence": row.evidence, "evidence_url": row.evidence_url,
        "reflection": row.reflection, "created_at": timestamp(row.created_at),
    }


def prediction_info(session, prediction, resolutions=None):
    result = {key: getattr(prediction, key) for key in (
        "id", "kind", "direction_id", "paper_version_id", "parent_id", "proposition",
        "probability", "reason", "baseline", "conditions", "metric", "threshold", "due_on",
    )}
    result["created_at"] = timestamp(prediction.created_at)
    if resolutions is None:
        resolutions = session.scalars(select(Resolution).where(
            Resolution.prediction_id == prediction.id
        ).order_by(Resolution.revision)).all()
    result["resolutions"] = [resolution_info(row) for row in resolutions]
    return result


def create_prediction(session, data):
    if data.direction_id:
        get_or_404(session, Direction, data.direction_id)
    paper = None
    if data.paper_version_id:
        paper, _ = load_version(session, data.paper_version_id)
    values = data.model_dump(mode="json")
    if data.kind == "reading":
        if paper is None or data.parent_id or any(
            (data.baseline, data.conditions, data.metric, data.threshold, data.due_on)
        ):
            raise HTTPException(422, "读前预测需要指定论文")
        if paper.revealed_at:
            raise HTTPException(409, "这篇论文已经揭晓")
        paper.revealed_at = now()
        paper.reveal_method = "predicted"
    else:
        if not all((data.baseline, data.conditions, data.metric, data.threshold, data.due_on)):
            raise HTTPException(422, "请填写基线、条件、指标、判定阈值和回填日")
        if paper and not paper.revealed_at:
            raise HTTPException(403, "请先揭晓论文")
        if data.parent_id:
            parent = get_or_404(session, Prediction, data.parent_id)
            history = prediction_info(session, parent)["resolutions"]
            if parent.kind != "reading" or not history or history[-1]["outcome"] != "insufficient":
                raise HTTPException(409, "仅可从标记为论文未验证的读前预测创建")
            if data.paper_version_id and data.paper_version_id != parent.paper_version_id:
                raise HTTPException(422, "关联论文须与原预测一致")
            values["paper_version_id"] = parent.paper_version_id
            values["direction_id"] = data.direction_id or parent.direction_id
    if paper and not values["direction_id"]:
        values["direction_id"] = paper.direction_id
    prediction = Prediction(**values)
    session.add(prediction)
    session.flush()
    return prediction_info(session, prediction, [])


def append_resolution(session, prediction, data):
    previous = prediction_info(session, prediction)["resolutions"]
    if prediction.kind == "reading" and data.outcome == "changed":
        raise HTTPException(422, "读前预测不能使用条件改变")
    if prediction.kind == "experiment" and data.outcome in {"yes", "no"} and not data.evidence_url:
        raise HTTPException(422, "请附上实验运行记录链接")
    values = data.model_dump(mode="json")
    row = Resolution(prediction_id=prediction.id, revision=len(previous) + 1, **values)
    session.add(row)
    session.flush()
    return resolution_info(row)


def list_predictions(session, days=None, direction_id=None, kind=None, paper_version_id=None):
    query = select(Prediction).order_by(Prediction.created_at.desc())
    if days is not None:
        query = query.where(Prediction.created_at >= now() - timedelta(days=days))
    if direction_id:
        query = query.where(Prediction.direction_id == direction_id)
    if kind:
        query = query.where(Prediction.kind == kind)
    if paper_version_id:
        query = query.where(Prediction.paper_version_id == paper_version_id)
    predictions = session.scalars(query).all()
    if not predictions:
        return []
    history = {}
    resolution_query = select(Resolution).where(
        Resolution.prediction_id.in_([entry.id for entry in predictions])
    ).order_by(Resolution.revision)
    for row in session.scalars(resolution_query):
        history.setdefault(row.prediction_id, []).append(row)
    return [prediction_info(session, entry, history.get(entry.id, [])) for entry in predictions]


def review(entries):
    scores = []
    misses = []
    pending = 0
    for entry in entries:
        if not entry["resolutions"]:
            pending += 1
            continue
        outcome = entry["resolutions"][-1]["outcome"]
        if outcome not in {"yes", "no"}:
            continue
        probability = entry["probability"] / 100
        target = int(outcome == "yes")
        error = abs(probability - target)
        scores.append(error ** 2)
        if error >= 0.75:
            misses.append(entry)
    return {
        "pending": pending, "scored": len(scores),
        "brier": round(sum(scores) / len(scores), 4) if scores else None,
        "misses": misses, "entries": entries,
    }


def csv_export(entries):
    stream = io.StringIO(newline="")
    fields = (
        "id", "kind", "direction_id", "paper_version_id", "parent_id", "proposition", "probability",
        "reason", "created_at", "baseline", "conditions", "metric", "threshold", "due_on",
        "revision", "outcome", "evidence", "evidence_url", "reflection", "resolved_at",
    )
    writer = csv.DictWriter(stream, fieldnames=fields)
    writer.writeheader()
    for entry in entries:
        for resolution in entry["resolutions"] or [{}]:
            row = {key: entry.get(key, resolution.get(key, "")) for key in fields}
            row["resolved_at"] = resolution.get("created_at", "")
            for key, value in row.items():
                if isinstance(value, str) and value.lstrip()[:1] in {"=", "+", "-", "@"}:
                    row[key] = "'" + value
            writer.writerow(row)
    return "\ufeff" + stream.getvalue()
