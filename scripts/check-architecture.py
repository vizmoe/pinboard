#!/usr/bin/env python3
"""Static architecture boundary checker for PinboardKit.

Enforces four falsifiable invariants across Sources/PinboardKit:
  1. [DAG]        Exact acyclic layered domain dependency matrix (0 cycles, 0 incoming edges to App).
  2. [BOUNDARY]   Content-agnostic Windows/ and headless History/ (no ImagePinView in History/).
  3. [COMPLEXITY] Max 500 LOC per Swift file and 0 try!/as!/@unchecked Sendable suppressions.
  4. [PUBLIC_API] PinboardKit exposes only AppDelegate as a public top-level type.

Run directly (`python3 scripts/check-architecture.py`) or via ArchitectureGuardTests
in `swift test` (which also runs negative-control tests using `--root <fixture>`).
"""

from __future__ import annotations

import argparse
import collections
import pathlib
import re
import sys

ALLOWED_DEPS: dict[str, set[str]] = {
    "Core": set(),
    "UI": {"Core"},
    "Markdown": {"Core"},
    "Clipboard": {"Core"},
    "Settings": {"Core", "UI"},
    "Windows": {"Core", "UI"},
    "Text": {"Core", "Markdown", "UI", "Windows"},
    "Image": {"Core", "UI", "Windows"},
    "History": {"Core", "Markdown", "Image", "UI", "Windows"},
    "App": {"Core", "UI", "Markdown", "Clipboard", "Settings", "Windows", "Text", "Image", "History"},
}

WINDOWS_FORBIDDEN_SYMBOLS = frozenset({
    "TextPinView",
    "ImagePinView",
    "AnnotationStore",
    "AnnotationCanvasView",
    "MarkdownTheme",
    "MarkdownRenderer",
    "ClipboardReader",
})

HISTORY_FORBIDDEN_SYMBOLS = frozenset({
    "ImagePinView",
    "AnnotationCanvasView",
    "AnnotationToolbar",
})

MAX_FILE_LOC = 500
ALLOWED_PUBLIC_TYPES = frozenset({"AppDelegate"})

ATTR_PREFIX = r"(?:@[A-Za-z_][A-Za-z0-9_.]*(?:\([^()\n]*\))?\s+)*"

TOP_LEVEL_DECL_RE = re.compile(
    rf"^{ATTR_PREFIX}"
    r"(?:(?:public|internal|final|indirect|open|nonisolated)\s+)*"
    r"(?:class|struct|enum|protocol|actor|typealias)\s+"
    r"([A-Z][A-Za-z0-9_]*)",
    re.MULTILINE,
)

PUBLIC_TOP_LEVEL_RE = re.compile(
    rf"^{ATTR_PREFIX}"
    r"(?:(?:final|indirect|open|nonisolated)\s+)*public\s+"
    r"(?:(?:final|indirect|open|nonisolated)\s+)*"
    r"(?:class|struct|enum|protocol|actor|typealias|extension|func|var|let)\s+"
    r"([A-Za-z_][A-Za-z0-9_]*)",
    re.MULTILINE,
)

SUPPRESSION_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("try!", re.compile(r"\btry!")),
    ("as!", re.compile(r"\bas!")),
    ("@unchecked Sendable", re.compile(r"@unchecked\s+Sendable\b")),
]

TOKEN_RE = re.compile(r"\b[A-Z][A-Za-z0-9_]*\b")


def strip_comments_and_strings(source: str) -> str:
    """Removes Swift comments (including nested block comments) and plain string
    literal text while preserving executable code inside Swift string
    interpolations (`\\(...)` and raw `\\#(...)`) and exact newline counts."""
    out: list[str] = []
    n = len(source)

    def consume_string(start: int, hash_count: int, multiline: bool) -> int:
        out.append(" ")
        i = start
        close_delim = ('"""' if multiline else '"') + ("#" * hash_count)
        escape_prefix = "\\" + ("#" * hash_count)
        interp_prefix = escape_prefix + "("

        while i < n:
            if source.startswith(close_delim, i):
                out.append(" ")
                return i + len(close_delim)
            if not multiline and source[i] == "\n":
                return i
            if source.startswith(interp_prefix, i):
                out.append(" (")
                i = scan_code(i + len(interp_prefix), stop_on_closing_paren=True)
                out.append(") ")
                continue
            if source.startswith(escape_prefix, i):
                i += len(escape_prefix)
                if i < n:
                    if source[i] == "\n":
                        out.append("\n")
                    i += 1
                continue
            if source[i] == "\n":
                out.append("\n")
            i += 1
        return i

    def scan_code(start: int, stop_on_closing_paren: bool) -> int:
        i = start
        paren_depth = 1 if stop_on_closing_paren else 0
        while i < n:
            ch = source[i]
            # Line comment
            if ch == "/" and i + 1 < n and source[i + 1] == "/":
                i += 2
                while i < n and source[i] != "\n":
                    i += 1
                continue
            # Block comment (supports nesting)
            if ch == "/" and i + 1 < n and source[i + 1] == "*":
                depth = 1
                i += 2
                while i < n and depth > 0:
                    if source[i] == "/" and i + 1 < n and source[i + 1] == "*":
                        depth += 1
                        i += 2
                    elif source[i] == "*" and i + 1 < n and source[i + 1] == "/":
                        depth -= 1
                        i += 2
                    else:
                        if source[i] == "\n":
                            out.append("\n")
                        i += 1
                out.append(" ")
                continue
            # Extended-delimiter raw string (#"..."# or #"""..."""#)
            if ch == "#":
                j = i
                while j < n and source[j] == "#":
                    j += 1
                hash_count = j - i
                if source.startswith('"""', j):
                    i = consume_string(j + 3, hash_count=hash_count, multiline=True)
                    continue
                if j < n and source[j] == '"':
                    i = consume_string(j + 1, hash_count=hash_count, multiline=False)
                    continue
            # Standard multiline or single-line string literal
            if source.startswith('"""', i):
                i = consume_string(i + 3, hash_count=0, multiline=True)
                continue
            if ch == '"':
                i = consume_string(i + 1, hash_count=0, multiline=False)
                continue
            if stop_on_closing_paren:
                if ch == "(":
                    paren_depth += 1
                elif ch == ")":
                    paren_depth -= 1
                    if paren_depth == 0:
                        return i + 1
            out.append(ch)
            i += 1
        return i

    scan_code(0, stop_on_closing_paren=False)
    return "".join(out)


def find_cycles(graph: dict[str, set[str]]) -> list[list[str]]:
    cycles: list[list[str]] = []
    state: dict[str, int] = {}  # 0=unvisited, 1=visiting, 2=done
    stack: list[str] = []

    def dfs(node: str) -> None:
        state[node] = 1
        stack.append(node)
        for nxt in sorted(graph.get(node, set())):
            st = state.get(nxt, 0)
            if st == 1:
                idx = stack.index(nxt)
                cycles.append(stack[idx:] + [nxt])
            elif st == 0:
                dfs(nxt)
        stack.pop()
        state[node] = 2

    for node in sorted(graph):
        if state.get(node, 0) == 0:
            dfs(node)
    return cycles


def line_number(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def check_repository(repo_root: pathlib.Path) -> tuple[list[str], dict[str, set[str]], int, tuple[int, str]]:
    kit_root = repo_root / "Sources" / "PinboardKit"
    if not kit_root.is_dir():
        return [f"[DAG] Missing Sources/PinboardKit directory under {repo_root}"], {}, 0, (0, "")

    violations: list[str] = []
    type_owner: dict[str, str] = {}
    files_by_domain: dict[str, list[tuple[pathlib.Path, str, int]]] = collections.defaultdict(list)
    total_files = 0
    max_loc = (0, "")

    for entry in sorted(kit_root.iterdir()):
        if entry.is_dir() and not entry.name.startswith("."):
            if entry.name not in ALLOWED_DEPS:
                violations.append(
                    f"[DAG] Unknown domain directory Sources/PinboardKit/{entry.name} "
                    f"(register it in ALLOWED_DEPS in scripts/check-architecture.py)"
                )

    for path in sorted(kit_root.rglob("*.swift")):
        rel = path.relative_to(kit_root)
        if len(rel.parts) < 2:
            violations.append(f"[DAG] Swift file outside a domain folder: Sources/PinboardKit/{rel}")
            continue
        domain = rel.parts[0]
        raw = path.read_text(encoding="utf-8")
        loc = len(raw.splitlines())
        total_files += 1
        if loc > max_loc[0]:
            max_loc = (loc, str(path.relative_to(repo_root)))

        if loc > MAX_FILE_LOC:
            violations.append(
                f"[COMPLEXITY] {path.relative_to(repo_root)} has {loc} LOC (ceiling: {MAX_FILE_LOC})"
            )

        scrubbed = strip_comments_and_strings(raw)
        files_by_domain[domain].append((path, scrubbed, loc))

        for match in TOP_LEVEL_DECL_RE.finditer(scrubbed):
            type_name = match.group(1)
            type_owner[type_name] = domain

        for label, pattern in SUPPRESSION_PATTERNS:
            for match in pattern.finditer(scrubbed):
                ln = line_number(scrubbed, match.start())
                violations.append(
                    f"[COMPLEXITY] Forbidden `{label}` in {path.relative_to(repo_root)}:{ln}"
                )

        for match in PUBLIC_TOP_LEVEL_RE.finditer(scrubbed):
            symbol = match.group(1)
            if not (domain == "App" and symbol in ALLOWED_PUBLIC_TYPES):
                ln = line_number(scrubbed, match.start())
                violations.append(
                    f"[PUBLIC_API] Unauthorized public top-level declaration `{symbol}` "
                    f"in {path.relative_to(repo_root)}:{ln} (only AppDelegate may be public)"
                )

    observed_deps: dict[str, set[str]] = {d: set() for d in files_by_domain}

    for domain, entries in sorted(files_by_domain.items()):
        allowed = ALLOWED_DEPS.get(domain, set())
        for path, scrubbed, _ in entries:
            rel_str = str(path.relative_to(repo_root))
            if domain == "Windows":
                for forbidden in sorted(WINDOWS_FORBIDDEN_SYMBOLS):
                    match = re.search(rf"\b{forbidden}\b", scrubbed)
                    if match:
                        ln = line_number(scrubbed, match.start())
                        violations.append(
                            f"[BOUNDARY] Content-agnostic Windows/ references `{forbidden}` at {rel_str}:{ln}"
                        )
            if domain == "History":
                for forbidden in sorted(HISTORY_FORBIDDEN_SYMBOLS):
                    match = re.search(rf"\b{forbidden}\b", scrubbed)
                    if match:
                        ln = line_number(scrubbed, match.start())
                        violations.append(
                            f"[BOUNDARY] Headless History/ references `{forbidden}` at {rel_str}:{ln}"
                        )

            seen_disallowed: set[tuple[str, str]] = set()
            for match in TOKEN_RE.finditer(scrubbed):
                tok = match.group(0)
                owner = type_owner.get(tok)
                if owner is None or owner == domain:
                    continue
                observed_deps[domain].add(owner)
                if owner not in allowed and (owner, tok) not in seen_disallowed:
                    seen_disallowed.add((owner, tok))
                    ln = line_number(scrubbed, match.start())
                    violations.append(
                        f"[DAG] Disallowed edge {domain} -> {owner} via `{tok}` at {rel_str}:{ln} "
                        f"(allowed for {domain}: {sorted(allowed)})"
                    )

    for cycle in find_cycles(observed_deps):
        violations.append(f"[DAG] Dependency cycle detected: {' -> '.join(cycle)}")

    return violations, observed_deps, total_files, max_loc


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Verify PinboardKit architecture boundaries.")
    parser.add_argument(
        "--root",
        type=pathlib.Path,
        default=pathlib.Path(__file__).resolve().parent.parent,
        help="Repository root directory containing Sources/PinboardKit",
    )
    args = parser.parse_args(argv)

    violations, deps, total_files, max_loc = check_repository(args.root.resolve())
    if violations:
        print(f"Architecture check FAILED with {len(violations)} violation(s):", file=sys.stderr)
        for violation in violations:
            print(f"  - {violation}", file=sys.stderr)
        return 1

    print(
        f"Architecture check PASSED ({total_files} files, {len(deps)} domains, "
        f"max LOC {max_loc[0]} in {max_loc[1]}, 0 cycles, 0 violations)."
    )
    for domain in sorted(deps):
        print(f"  {domain:10s} -> {sorted(deps[domain])}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
