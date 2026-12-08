"""Train a query-to-target classifier without pretrained vocabulary or weights.

Run: python server/ml/train_model.py
Install first: python -m pip install scikit-learn joblib
Synthetic-data scores are preliminary; evaluate separately on real user queries.
"""

import argparse
import csv
import json
import re
from collections import Counter
from pathlib import Path

import joblib
import sklearn
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score, classification_report, f1_score
from sklearn.model_selection import GroupShuffleSplit
from sklearn.pipeline import Pipeline

BASE = Path(__file__).resolve().parent


def read_data(path):
    queries, targets, seen = [], [], {}
    with path.open(encoding="utf-8-sig", newline="") as file:
        reader = csv.DictReader(file)
        if reader.fieldnames != ["query", "target"]:
            raise ValueError("CSV headers must be query,target in that order.")
        for number, row in enumerate(reader, 2):
            query = (row.get("query") or "").strip()
            target = (row.get("target") or "").strip()
            if not query or not target or None in row:
                raise ValueError(f"Invalid or empty CSV fields at line {number}.")
            key = " ".join(re.findall(r"\w+", query.lower()))
            if key in seen:
                if seen[key] != target:
                    raise ValueError(f"Conflicting target at line {number}.")
                continue
            seen[key] = target
            queries.append(query)
            targets.append(target)
    if len(set(targets)) < 2:
        raise ValueError("At least two target classes are required.")
    return queries, targets


def split_data(queries, targets):
    # Keep queries sharing an opening phrase together, rather than scattering
    # simple substitutions of one generated template across evaluation sets.
    # This heuristic does not replace independently authored evaluation data.
    groups = [" ".join(re.findall(r"\w+", q.lower())[:3]) for q in queries]
    expected = set(targets)
    indices = list(range(len(queries)))
    for seed in range(42, 242):
        first = GroupShuffleSplit(n_splits=1, test_size=0.2, random_state=seed)
        train_val, test = next(first.split(indices, targets, groups))
        second = GroupShuffleSplit(n_splits=1, test_size=0.2, random_state=seed)
        train_rel, val_rel = next(second.split(
            train_val, [targets[i] for i in train_val],
            [groups[i] for i in train_val],
        ))
        train = train_val[train_rel]
        val = train_val[val_rel]
        if all({targets[i] for i in part} == expected for part in [train, val, test]):
            return train, val, test
    raise ValueError("Cannot create grouped splits with every class represented. "
                     "Add varied wording to underrepresented classes.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data", type=Path, default=BASE / "data" / "queries.csv")
    parser.add_argument("--output", type=Path, default=BASE / "models")
    args = parser.parse_args()
    queries, targets = read_data(args.data)
    train, val, test = split_data(queries, targets)
    x_train = [queries[i] for i in train]
    y_train = [targets[i] for i in train]
    best_model, best_score, best_c = None, -1, None
    validation_scores = {}
    for c in [0.5, 1.0, 3.0, 10.0]:
        model = Pipeline([
            ("tfidf", TfidfVectorizer(lowercase=True, ngram_range=(1, 2),
                                      sublinear_tf=True)),
            ("classifier", LogisticRegression(C=c, max_iter=2000,
                                               class_weight="balanced",
                                               random_state=42)),
        ])
        # Vocabulary, IDF statistics and classifier weights use training only.
        model.fit(x_train, y_train)
        predictions = model.predict([queries[i] for i in val])
        score = f1_score([targets[i] for i in val], predictions,
                         average="macro", zero_division=0)
        validation_scores[str(c)] = score
        if score > best_score:
            best_model, best_score, best_c = model, score, c
    actual = [targets[i] for i in test]
    predicted = best_model.predict([queries[i] for i in test])
    report = {
        "rows": len(queries), "targets": dict(Counter(targets)),
        "split_sizes": {"train": len(train), "validation": len(val), "test": len(test)},
        "split_method": "Grouped by first three normalized words; preliminary synthetic evaluation",
        "validation_macro_f1_by_C": validation_scores, "selected_C": best_c,
        "test_accuracy": accuracy_score(actual, predicted),
        "test_macro_f1": f1_score(actual, predicted, average="macro", zero_division=0),
        "test_classification_report": classification_report(
            actual, predicted, output_dict=True, zero_division=0),
        "sklearn_version": sklearn.__version__,
        "limitations": "Validate with independent human-written queries. Probability "
                       "scores are not calibrated. This model does not resolve "
                       "buildings, room numbers, coordinates or distances.",
    }
    args.output.mkdir(parents=True, exist_ok=True)
    joblib.dump(best_model, args.output / "search_model.joblib")
    (args.output / "evaluation.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    for name, part in [("train", train), ("validation", val), ("test", test)]:
        with (args.output / f"{name}.csv").open("w", encoding="utf-8", newline="") as file:
            writer = csv.writer(file)
            writer.writerow(["query", "target"])
            writer.writerows((queries[i], targets[i]) for i in part)
    print(f"Saved: {args.output / 'search_model.joblib'}")
    print(f"Test accuracy: {report['test_accuracy']:.3f}")
    print(f"Test macro F1: {report['test_macro_f1']:.3f}")
    print("These are preliminary scores on synthetic data, not real-user accuracy.")


if __name__ == "__main__":
    main()

