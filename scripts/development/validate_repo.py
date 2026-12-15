#!/usr/bin/env python3
"""Repository integrity checks for Flowdown (docs, HTML prototype, and project manifests)."""
from html.parser import HTMLParser
from pathlib import Path
import sys


class StructureChecker(HTMLParser):
    def __init__(self) -> None:
        super().__init__()
        self.open_tags: list[str] = []
        self.void_tags = {
            "area", "base", "br", "col", "embed", "hr", "img", "input",
            "link", "meta", "param", "source", "track", "wbr",
        }

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag.lower() not in self.void_tags:
            self.open_tags.append(tag.lower())

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t in self.void_tags:
            return
        if t in self.open_tags:
            while self.open_tags:
                popped = self.open_tags.pop()
                if popped == t:
                    break


def main() -> int:
    root = Path(__file__).resolve().parents[2]
    required_files = [
        "Flowdown-Architecture.md",
        "Flowdown.html",
        "docs/development/architecture.md",
        "docs/development/acceptance.md",
        "docs/development/workflow.md",
        "FlowdownApp/project.yml",
        "FlowdownApp/Resources/Info.plist",
    ]
    missing = [p for p in required_files if not (root / p).is_file()]
    if missing:
        print(f"Missing required files: {missing}", file=sys.stderr)
        return 1

    empty = [p for p in required_files if (root / p).stat().st_size == 0]
    if empty:
        print(f"Empty required files: {empty}", file=sys.stderr)
        return 1

    html_text = (root / "Flowdown.html").read_text(encoding="utf-8")
    if "<script>" not in html_text or "</script>" not in html_text:
        print("Flowdown.html missing balanced <script> block", file=sys.stderr)
        return 1

    parser = StructureChecker()
    parser.feed(html_text)
    if "script" in parser.open_tags or "style" in parser.open_tags:
        print(f"Flowdown.html has unclosed critical tags: {parser.open_tags}", file=sys.stderr)
        return 1

    swift_files = list((root / "FlowdownApp" / "Sources").rglob("*.swift"))
    if not swift_files:
        print("No Swift source files found under FlowdownApp/Sources", file=sys.stderr)
        return 1

    print(f"Repo checks passed ({len(required_files)} required files, {len(swift_files)} Swift files).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
