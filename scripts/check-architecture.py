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

SUPPRESSION_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("try!", re.compile(r"\btry!")),
    ("as!", re.compile(r"\bas!")),
    ("@unchecked Sendable", re.compile(r"@unchecked\s+(?:[A-Za-z_][A-Za-z0-9_]*\.)*Sendable\b")),
]

TOKEN_RE = re.compile(r"\b[A-Z][A-Za-z0-9_]*\b")

REGEX_LEADING_KEYWORDS = frozenset({
    "return", "case", "in", "where", "if", "while", "guard", "switch",
    "throw", "yield", "await", "try", "is", "as",
})
REGEX_LEADING_CHARS = frozenset("=([{,:;&|~^+-*%<>")

SWIFT_SCAN_TOKEN_RE = re.compile(
    r"@[A-Za-z_][A-Za-z0-9_.]*"
    r"|#[A-Za-z_][A-Za-z0-9_]*"
    r"|`[A-Za-z_][A-Za-z0-9_]*`"
    r"|[A-Za-z_][A-Za-z0-9_]*"
    r"|\n"
    r"|[^\s]"
)

ACCESS_PUBLIC_MODIFIERS = frozenset({"public", "open"})
ACCESS_NONPUBLIC_MODIFIERS = frozenset({"internal", "fileprivate", "private", "package"})
OTHER_DECL_MODIFIERS = frozenset({
    "final", "indirect", "nonisolated", "static", "override", "convenience",
    "required", "dynamic", "optional", "mutating", "nonmutating", "lazy",
    "weak", "unowned", "consuming", "borrowing", "distributed", "async",
    "prefix", "infix", "postfix",
})
CLASS_MODIFIER_FOLLOWERS = frozenset({
    "func", "var", "let", "subscript", "override", "final", "dynamic",
    "public", "open", "internal", "fileprivate", "private", "package", "nonisolated",
})
TYPE_DECL_KEYWORDS = frozenset({"class", "struct", "enum", "protocol", "actor", "typealias"})
MEMBER_DECL_KEYWORDS = frozenset({"func", "var", "let", "init", "subscript"})


def strip_comments_and_strings(source: str) -> str:
    """Removes Swift comments (including nested block comments), string literal
    text, and Swift regex literals (`/.../` and `#/.../#`) while preserving
    executable code inside string interpolations (`\\(...)` / `\\#(...)`) and
    exact newline counts."""
    out: list[str] = []
    n = len(source)

    def can_start_bare_regex() -> bool:
        # Walk backwards over emitted tokens/chars skipping whitespace to check
        # whether `/` is in expression-start position rather than division.
        idx = len(out) - 1
        while idx >= 0:
            chunk = out[idx]
            k = len(chunk) - 1
            while k >= 0 and chunk[k] in (" ", "\t", "\n", "\r"):
                k -= 1
            if k >= 0:
                last_ch = chunk[k]
                if last_ch in REGEX_LEADING_CHARS:
                    return True
                if last_ch.isalnum() or last_ch == "_":
                    chars: list[str] = []
                    ci, ck = idx, k
                    while ci >= 0:
                        cchunk = out[ci]
                        while ck >= 0 and (cchunk[ck].isalnum() or cchunk[ck] == "_"):
                            chars.append(cchunk[ck])
                            ck -= 1
                        if ck >= 0:
                            break
                        ci -= 1
                        if ci >= 0:
                            ck = len(out[ci]) - 1
                    word = "".join(reversed(chars))
                    return word in REGEX_LEADING_KEYWORDS
                return False
            idx -= 1
        return True

    def find_bare_regex_end(start: int) -> int | None:
        # Swift bare regex literals forbid leading horizontal space and newlines.
        if start + 1 >= n or source[start + 1] in (" ", "\t", "\n", "\r", "/", "*"):
            return None
        k = start + 1
        in_char_class = False
        while k < n:
            c = source[k]
            if c in ("\n", "\r"):
                return None
            if c == "\\":
                if k + 1 >= n or source[k + 1] in ("\n", "\r"):
                    return None
                k += 2
                continue
            if c == "[" and not in_char_class:
                in_char_class = True
                k += 1
                continue
            if c == "]" and in_char_class:
                in_char_class = False
                k += 1
                continue
            if c == "/" and not in_char_class:
                return k + 1
            k += 1
        return None

    def consume_extended_regex(start: int, hash_count: int) -> int:
        out.append(" ")
        close_delim = "/" + ("#" * hash_count)
        i = start
        while i < n:
            if source.startswith(close_delim, i):
                out.append(" ")
                return i + len(close_delim)
            if source[i] == "\n":
                out.append("\n")
            i += 1
        return i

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
            # Bare Swift regex literal (/pattern/)
            if ch == "/" and can_start_bare_regex():
                end = find_bare_regex_end(i)
                if end is not None:
                    out.append(" ")
                    i = end
                    continue
            # Extended-delimiter raw string (#"..."# / #"""..."""#) or regex (#/.../#)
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
                if j < n and source[j] == "/":
                    i = consume_extended_regex(j + 1, hash_count=hash_count)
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


def scan_declarations(scrubbed: str) -> tuple[list[str], list[tuple[str, str | None, int]]]:
    """Brace-depth-aware Swift declaration scanner over comment/string-scrubbed code.

    Returns:
      - top_level_types: capitalized type/typealias names declared at brace depth 0
      - public_decls: (symbol, extension_owner_or_None, offset) for every `public`
        or `open` declaration at top level or directly inside an `extension` body
    """
    tokens: list[tuple[str, str, int]] = []
    for match in SWIFT_SCAN_TOKEN_RE.finditer(scrubbed):
        raw_tok = match.group(0)
        offset = match.start()
        if raw_tok == "\n":
            tokens.append(("NEWLINE", "\n", offset))
        elif raw_tok.startswith("@") and len(raw_tok) > 1:
            tokens.append(("AT", raw_tok, offset))
        elif raw_tok.startswith("#") and len(raw_tok) > 1:
            tokens.append(("DIRECTIVE", raw_tok, offset))
        elif raw_tok.startswith("`") and raw_tok.endswith("`"):
            tokens.append(("IDENT", raw_tok[1:-1], offset))
        elif raw_tok[0].isalpha() or raw_tok[0] == "_":
            tokens.append(("IDENT", raw_tok, offset))
        else:
            tokens.append(("PUNCT", raw_tok, offset))

    top_level_types: list[str] = []
    public_decls: list[tuple[str, str | None, int]] = []
    scope_stack: list[tuple[str, str | None]] = []
    at_stmt_start = True
    i = 0
    count = len(tokens)

    def skip_balanced_parens(idx: int) -> int:
        if idx >= count or tokens[idx][1] != "(":
            return idx
        depth = 0
        while idx < count:
            tok_text = tokens[idx][1]
            if tok_text == "(":
                depth += 1
            elif tok_text == ")":
                depth -= 1
                if depth == 0:
                    return idx + 1
            idx += 1
        return idx

    def skip_to_body_lbrace(idx: int) -> int | None:
        paren_depth = 0
        bracket_depth = 0
        while idx < count:
            tok_text = tokens[idx][1]
            if tok_text == "(":
                paren_depth += 1
            elif tok_text == ")" and paren_depth > 0:
                paren_depth -= 1
            elif tok_text == "[":
                bracket_depth += 1
            elif tok_text == "]" and bracket_depth > 0:
                bracket_depth -= 1
            elif tok_text == "{" and paren_depth == 0 and bracket_depth == 0:
                return idx
            elif tok_text in (";", "}") and paren_depth == 0 and bracket_depth == 0:
                return None
            idx += 1
        return None

    while i < count:
        kind, text, _ = tokens[i]
        if kind == "NEWLINE" or text == ";":
            at_stmt_start = True
            i += 1
            continue
        if text == "{":
            scope_stack.append(("other", None))
            at_stmt_start = True
            i += 1
            continue
        if text == "}":
            if scope_stack:
                scope_stack.pop()
            at_stmt_start = True
            i += 1
            continue
        if kind == "DIRECTIVE" and text in ("#if", "#elseif", "#else", "#endif", "#warning", "#error"):
            i += 1
            while i < count and tokens[i][0] != "NEWLINE":
                i += 1
            at_stmt_start = True
            continue

        in_top_level = len(scope_stack) == 0
        in_extension = len(scope_stack) > 0 and scope_stack[-1][0] == "extension"

        if at_stmt_start and (in_top_level or in_extension):
            j = i
            public_offset: int | None = None
            while j < count:
                tk, tv, toff = tokens[j]
                if tk == "AT":
                    j += 1
                    if j < count and tokens[j][1] == "(":
                        j = skip_balanced_parens(j)
                    while j < count and tokens[j][0] == "NEWLINE":
                        j += 1
                    continue
                if tk == "IDENT" and tv in ACCESS_PUBLIC_MODIFIERS:
                    if public_offset is None:
                        public_offset = toff
                    j += 1
                    if j < count and tokens[j][1] == "(":
                        j = skip_balanced_parens(j)
                    continue
                if tk == "IDENT" and tv in ACCESS_NONPUBLIC_MODIFIERS:
                    j += 1
                    if j < count and tokens[j][1] == "(":
                        j = skip_balanced_parens(j)
                    continue
                if tk == "IDENT" and tv in OTHER_DECL_MODIFIERS:
                    j += 1
                    if tv == "unowned" and j < count and tokens[j][1] == "(":
                        j = skip_balanced_parens(j)
                    continue
                if tk == "IDENT" and tv == "class":
                    if j + 1 < count and tokens[j + 1][0] == "IDENT" and tokens[j + 1][1] in CLASS_MODIFIER_FOLLOWERS:
                        j += 1
                        continue
                break

            if j < count and tokens[j][0] == "IDENT":
                kw = tokens[j][1]
                ext_owner = scope_stack[-1][1] if in_extension else None

                if kw == "extension":
                    k = j + 1
                    parts: list[str] = []
                    if k < count and tokens[k][0] == "IDENT":
                        parts.append(tokens[k][1])
                        k += 1
                        while k + 1 < count and tokens[k][1] == "." and tokens[k + 1][0] == "IDENT":
                            parts.append(tokens[k + 1][1])
                            k += 2
                    extended_name = ".".join(parts) if parts else "extension"
                    if public_offset is not None:
                        public_decls.append((extended_name, ext_owner, public_offset))
                    lbrace = skip_to_body_lbrace(k)
                    if lbrace is not None:
                        scope_stack.append(("extension", extended_name))
                        at_stmt_start = True
                        i = lbrace + 1
                        continue
                    at_stmt_start = False
                    i = k
                    continue

                if kw in TYPE_DECL_KEYWORDS:
                    k = j + 1
                    type_name = tokens[k][1] if (k < count and tokens[k][0] == "IDENT") else ""
                    if type_name:
                        k += 1
                        if in_top_level and type_name[0].isupper():
                            top_level_types.append(type_name)
                        if public_offset is not None:
                            public_decls.append((type_name, ext_owner, public_offset))
                    if kw == "typealias":
                        at_stmt_start = False
                        i = k
                        continue
                    lbrace = skip_to_body_lbrace(k)
                    if lbrace is not None:
                        scope_stack.append(("type", type_name or None))
                        at_stmt_start = True
                        i = lbrace + 1
                        continue
                    at_stmt_start = False
                    i = k
                    continue

                if kw in MEMBER_DECL_KEYWORDS:
                    k = j + 1
                    if kw in ("init", "subscript"):
                        symbol = kw
                    elif k < count and tokens[k][0] == "IDENT":
                        symbol = tokens[k][1]
                        k += 1
                    else:
                        symbol = kw
                    if public_offset is not None:
                        public_decls.append((symbol, ext_owner, public_offset))
                    at_stmt_start = False
                    i = k
                    continue

        at_stmt_start = False
        i += 1

    return top_level_types, public_decls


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

        top_level_types, public_decls = scan_declarations(scrubbed)
        for type_name in top_level_types:
            type_owner[type_name] = domain

        for label, pattern in SUPPRESSION_PATTERNS:
            for match in pattern.finditer(scrubbed):
                ln = line_number(scrubbed, match.start())
                violations.append(
                    f"[COMPLEXITY] Forbidden `{label}` in {path.relative_to(repo_root)}:{ln}"
                )

        for symbol, ext_owner, offset in public_decls:
            target = ext_owner if ext_owner is not None else symbol
            if not (domain == "App" and target in ALLOWED_PUBLIC_TYPES):
                ln = line_number(scrubbed, offset)
                qual = f"extension {ext_owner}.{symbol}" if ext_owner is not None else symbol
                violations.append(
                    f"[PUBLIC_API] Unauthorized public/open declaration `{qual}` "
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
