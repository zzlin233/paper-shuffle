from datetime import timedelta

from sqlalchemy import select

from .auth import password_hash
from .db import Account, Direction, Edition, Paper, PaperVersion, Prediction, Resolution, now
from .library import SHANGHAI


def seed_demo(store):
    if store.engine.dialect.name != "sqlite":
        raise SystemExit("Demo data requires a local SQLite database.")
    with store.session(write=True) as session:
        if session.scalar(select(Account)):
            raise SystemExit("Demo requires an empty database.")
        session.add(Account(username="demo", password_hash=password_hash("paper-shuffle-demo")))
        directions = [
            Direction(name="高效机器学习", categories=["cs.LG", "cs.AI"], keywords=["training"]),
            Direction(name="计算机视觉", categories=["cs.CV"], keywords=["representation"]),
            Direction(name="预训练与微调", categories=["cs.CL"], keywords=["fine-tuning"]),
        ]
        session.add_all(directions)
        session.flush()
        samples = [
            ("What Matters in Data-Efficient Fine-Tuning?",
             "We compare matched compute budgets across low-data conditions. "
             "Under the same recipe, balanced sampling accounts for most of the observed improvement.",
             ["cs.LG", "cs.AI"]),
            ("Beyond Accuracy: Evaluating Retrieval under Distribution Shift",
             "Retrieval accuracy degrades under a temporal split despite stable in-domain performance.",
             ["cs.LG"]),
            ("A Closer Look at Compute-Matched Scaling Laws",
             "We evaluate model and data scaling while holding the training FLOP budget constant.",
             ["cs.AI"]),
            ("When Synthetic Data Helps Small Language Models",
             "We vary the data mixture at a fixed token budget and observe that diversity matters.",
             ["cs.LG", "cs.CL"]),
            ("Representation Drift in Low-Rank Adaptation",
             "We measure the effect of low-rank adaptation on feature distances.",
             ["cs.CV", "cs.LG"]),
        ]
        versions = []
        for index, (title, abstract, tags) in enumerate(samples):
            paper = Paper(source="demo", source_key=f"demo:{index}")
            session.add(paper)
            session.flush()
            version = PaperVersion(paper_id=paper.id, version=1, title=title, abstract=abstract,
                                   url="", authors=[], categories=tags, published_at=now(),
                                   updated_at=now())
            session.add(version)
            session.flush()
            versions.append(version.id)
        day = now().astimezone(SHANGHAI).date().isoformat()
        session.add_all([
            Edition(direction_id=directions[0].id, day=day, version_ids=versions),
            Edition(direction_id=directions[1].id, day=day, version_ids=versions[-1:]),
            Edition(direction_id=directions[2].id, day=day, version_ids=versions[3:4]),
        ])
        for index, (proposition, probability, outcome) in enumerate([
            ("相同训练预算下，均衡采样可将验证集准确率提高至少 2 个百分点", 75, None),
            ("时间切分会使 Recall@10 降低至少 5 个百分点", 80, "yes"),
            ("语料规模翻倍后，两个小模型的指标排序保持一致", 85, "no"),
        ]):
            prediction = Prediction(
                kind="experiment", direction_id=directions[0].id, proposition=proposition,
                probability=probability, reason="前一轮在相同预算下观察到了这个趋势。",
                baseline="固定训练预算的原始管线", conditions="同一数据集，同一随机种子",
                metric="验证集指标", threshold="达到命题给出的阈值", due_on=day,
                created_at=now() - timedelta(days=index + 1),
            )
            session.add(prediction)
            session.flush()
            if outcome:
                session.add(Resolution(prediction_id=prediction.id, revision=1, outcome=outcome,
                                       evidence="演示记录", evidence_url=None,
                                       reflection="下次增加不同随机种子的对照。"))
