import json
import logging
import os
from typing import Literal

from fastapi import FastAPI, File, HTTPException, Query, Request, UploadFile
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse, Response, StreamingResponse
from sqlalchemy import select

from .auth import authenticate, login
from .config import Settings
from .db import Direction, Exchange, Prediction, Store, now
from .ledger import (
    append_resolution, create_prediction, csv_export, get_or_404, list_predictions,
    load_version, once, paper_info, review,
)
from .library import add_manual, direction_info, exchange_info, feed
from .reading import MAX_PDF, ask_paper, pdf_path
from .schemas import Credentials, DirectionInput, ManualPaper, PredictionInput, Question, ResolutionInput

logger = logging.getLogger(__name__)


def event(name, payload):
    return f"event: {name}\ndata: {json.dumps(payload, ensure_ascii=False)}\n\n"


def create_app(settings=None, store=None):
    settings = settings or Settings()
    store = store or Store(settings)
    app = FastAPI(title="Paper Shuffle", version="0.1.0")
    if settings.cors_origins:
        app.add_middleware(CORSMiddleware, allow_origins=settings.cors_origins,
                           allow_methods=["GET", "POST", "PUT", "DELETE"], allow_headers=["*"])

    @app.middleware("http")
    async def privacy_headers(request, call_next):
        response = await call_next(request)
        response.headers["Cache-Control"] = "no-store"
        response.headers["X-Content-Type-Options"] = "nosniff"
        return response

    @app.get("/health")
    def health():
        with store.session() as session:
            session.execute(select(Direction.id).limit(1))
        return {"status": "ok"}

    @app.post("/v1/session")
    def session_create(data: Credentials):
        with store.session(write=True) as session:
            return login(session, data.username.strip(), data.password)

    @app.delete("/v1/session", status_code=204)
    def session_end(request: Request):
        with store.session(write=True) as session:
            session.delete(authenticate(session, request))

    @app.get("/v1/feed")
    def get_feed(request: Request, direction_id: str | None = None):
        with store.session() as session:
            authenticate(session, request)
            return feed(session, direction_id)

    @app.post("/v1/directions", status_code=201)
    def direction_create(data: DirectionInput, request: Request):
        with store.session(write=True) as session:
            authenticate(session, request)

            def save():
                row = Direction(**data.model_dump())
                session.add(row)
                session.flush()
                return direction_info(row)

            return once(session, request, "add direction", data.model_dump(mode="json"), save)

    @app.put("/v1/directions/{direction_id}")
    def direction_edit(direction_id: str, data: DirectionInput, request: Request):
        with store.session(write=True) as session:
            authenticate(session, request)
            row = get_or_404(session, Direction, direction_id)
            for key, value in data.model_dump().items():
                setattr(row, key, value)
            return direction_info(row)

    @app.post("/v1/papers", status_code=201)
    def paper_create(data: ManualPaper, request: Request):
        with store.session(write=True) as session:
            authenticate(session, request)
            if data.direction_id:
                get_or_404(session, Direction, data.direction_id)
            return once(session, request, "add paper", data.model_dump(mode="json"),
                        lambda: add_manual(session, data))

    @app.get("/v1/papers/{version_id}")
    def paper_get(version_id: str, request: Request):
        with store.session() as session:
            authenticate(session, request)
            result = paper_info(*load_version(session, version_id))
            if result["revealed"]:
                result["llm_enabled"] = bool(settings.llm_model and settings.llm_url)
            return result

    @app.get("/v1/papers/{version_id}/predictions")
    def paper_predictions(version_id: str, request: Request):
        with store.session() as session:
            authenticate(session, request)
            load_version(session, version_id, revealed_only=True)
            return list_predictions(session, paper_version_id=version_id)

    @app.post("/v1/papers/{version_id}/reveal")
    def paper_reveal(version_id: str, request: Request):
        with store.session(write=True) as session:
            authenticate(session, request)
            paper, version = load_version(session, version_id)
            if not paper.revealed_at:
                paper.revealed_at = now()
                paper.reveal_method = "already_read"
            return paper_info(paper, version)

    @app.post("/v1/predictions", status_code=201)
    def prediction_create(data: PredictionInput, request: Request):
        with store.session(write=True) as session:
            authenticate(session, request)
            return once(session, request, "predict", data.model_dump(mode="json"),
                        lambda: create_prediction(session, data))

    @app.post("/v1/predictions/{prediction_id}/resolutions", status_code=201)
    def resolution_create(prediction_id: str, data: ResolutionInput, request: Request):
        with store.session(write=True) as session:
            authenticate(session, request)
            prediction = get_or_404(session, Prediction, prediction_id)
            return once(session, request, "resolve " + prediction_id, data.model_dump(mode="json"),
                        lambda: append_resolution(session, prediction, data))

    @app.get("/v1/review")
    def review_get(request: Request, days: int = Query(90, ge=1, le=36500),
                   direction_id: str | None = None, kind: Literal["reading", "experiment"] | None = None):
        with store.session() as session:
            authenticate(session, request)
            return review(list_predictions(session, days, direction_id, kind))

    @app.get("/v1/export")
    def export_get(request: Request, format: Literal["csv", "json"] = "json"):
        with store.session() as session:
            authenticate(session, request)
            entries = list_predictions(session)
        headers = {"Content-Disposition": f'attachment; filename="paper-shuffle.{format}"'}
        if format == "csv":
            return Response(csv_export(entries), media_type="text/csv", headers=headers)
        return JSONResponse({"schema_version": 1, "predictions": entries}, headers=headers)

    @app.post("/v1/papers/{version_id}/pdf", status_code=202)
    def pdf_upload(version_id: str, request: Request, file: UploadFile = File()):
        with store.session(write=True) as session:
            authenticate(session, request)
            _, version = load_version(session, version_id, revealed_only=True)
            if version.pdf_status not in {"none", "failed"}:
                raise HTTPException(409, "该版本已关联 PDF")
            content = file.file.read(MAX_PDF + 1)
            if len(content) > MAX_PDF:
                raise HTTPException(413, "PDF 不能超过 20 MB")
            if not content.startswith(b"%PDF-"):
                raise HTTPException(422, "文件必须是 PDF")
            target = pdf_path(settings, version.id)
            target.parent.mkdir(parents=True, exist_ok=True)
            temporary = target.with_suffix(".upload")
            temporary.write_bytes(content)
            os.replace(temporary, target)
            version.pdf_status = "queued"
        return {"pdf_status": "queued"}

    @app.get("/v1/papers/{version_id}/pdf")
    def pdf_get(version_id: str, request: Request):
        with store.session() as session:
            authenticate(session, request)
            _, version = load_version(session, version_id, revealed_only=True)
            path = pdf_path(settings, version.id)
            if version.pdf_status not in {"queued", "ready", "scanned"} or not path.is_file():
                raise HTTPException(404, "没有可用的 PDF")
        return FileResponse(path, media_type="application/pdf")

    @app.get("/v1/papers/{version_id}/chat")
    def chat_history(version_id: str, request: Request):
        with store.session() as session:
            authenticate(session, request)
            load_version(session, version_id, revealed_only=True)
            rows = session.scalars(select(Exchange).where(Exchange.version_id == version_id)
                                   .order_by(Exchange.created_at.desc()).limit(50)).all()
            return [exchange_info(row) for row in reversed(rows)]

    @app.post("/v1/papers/{version_id}/chat")
    def chat_send(version_id: str, data: Question, request: Request):
        with store.session() as session:
            authenticate(session, request)
            load_version(session, version_id, revealed_only=True)
        if not settings.llm_url or not settings.llm_model:
            raise HTTPException(503, "尚未配置模型")

        def respond():
            yield event("status", {"status": "searching"})
            try:
                yield event("answer", ask_paper(store, settings, version_id, data.question))
            except Exception as exc:
                logger.warning("Model request failed: %s", type(exc).__name__)
                yield event("error", {"detail": "模型暂时不可用，或返回格式不正确，请重试。"})

        return StreamingResponse(respond(), media_type="text/event-stream",
                                 headers={"X-Accel-Buffering": "no"})

    return app
