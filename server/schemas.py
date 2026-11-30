from datetime import date
from typing import Annotated, Literal

from pydantic import AfterValidator, BaseModel, ConfigDict, Field, HttpUrl, StringConstraints


def terms(items):
    return list(dict.fromkeys(items))


ShortText = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=160)]
Note = Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=6000)]
Category = Annotated[str, StringConstraints(pattern=r"^[A-Za-z0-9][A-Za-z0-9.-]{0,29}$")]


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=True)


class Credentials(Input):
    username: ShortText
    password: Annotated[str, StringConstraints(min_length=1, max_length=512)]
    model_config = ConfigDict(extra="forbid", str_strip_whitespace=False)


class DirectionInput(Input):
    name: ShortText = Field(max_length=100)
    categories: Annotated[list[Category], Field(min_length=1, max_length=12), AfterValidator(terms)]
    keywords: Annotated[list[ShortText], Field(max_length=20), AfterValidator(terms)] = []
    enabled: bool = True


class ManualPaper(Input):
    title: Note
    url: HttpUrl | None = None
    abstract: Annotated[str, StringConstraints(max_length=20000)] = ""
    published_on: date | None = None
    direction_id: str | None = None


class PredictionInput(Input):
    kind: Literal["reading", "experiment"]
    proposition: Note
    probability: int = Field(ge=0, le=100, strict=True)
    reason: Note
    direction_id: str | None = None
    paper_version_id: str | None = None
    parent_id: str | None = None
    baseline: Note | None = None
    conditions: Note | None = None
    metric: Note | None = None
    threshold: Note | None = None
    due_on: date | None = None


class ResolutionInput(Input):
    outcome: Literal["yes", "no", "insufficient", "changed"]
    evidence: Note
    evidence_url: HttpUrl | None = None
    reflection: Annotated[str, StringConstraints(max_length=6000)] = ""


class Question(Input):
    question: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=2000)]
