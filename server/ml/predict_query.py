"""Try the saved query classifier interactively or with one question."""

import argparse
from pathlib import Path

import joblib


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("query", nargs="?", help="English search question")
    parser.add_argument("--model", type=Path, default=(
        Path(__file__).resolve().parent / "models" / "search_model.joblib"
    ))
    args = parser.parse_args()
    if not args.model.is_file():
        parser.error(f"Model not found: {args.model}. Run train_model.py first.")
    # Load only the locally trained artifact you trust.
    model = joblib.load(args.model)

    def show(query):
        if not query.strip():
            print("Enter a non-empty question.")
            return
        scores = model.predict_proba([query])[0]
        ranked = sorted(zip(model.classes_, scores), key=lambda item: item[1], reverse=True)
        print(f"\nPredicted target: {ranked[0][0]}")
        for target, score in ranked[:3]:
            print(f"  {target}: {score:.3f}")
        print("Scores are uncalibrated; they do not guarantee correctness.")
        print("Building matching and nearest-location search are not included here.\n")

    if args.query is not None:
        show(args.query)
        return
    print("Enter an English query. Type exit to stop.")
    while True:
        try:
            query = input("Query: ").strip()
        except (EOFError, KeyboardInterrupt):
            print()
            break
        if query.lower() in {"exit", "quit"}:
            break
        show(query)


if __name__ == "__main__":
    main()
