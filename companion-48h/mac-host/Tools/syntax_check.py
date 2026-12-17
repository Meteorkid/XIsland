#!/usr/bin/env python3
"""Structural syntax self-check for the Swift sources in this package.

The authoring sandbox has no Swift toolchain, so this is a cheap guardrail,
NOT a compiler: it verifies balanced (), {} and [] outside strings/comments,
catches unterminated string literals / block comments, and flags leftover
TODO/FIXME markers. Real verification is `swift build && swift test` on a
Mac (see README "Verification checklist").
"""
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PAIRS = {")": "(", "}": "{", "]": "["}
OPENERS = set(PAIRS.values())


def strip_strings_and_comments(source: str, path: pathlib.Path) -> str:
    out = []
    i, n = 0, len(source)
    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            while i < n and source[i] != "\n":
                i += 1
        elif ch == "/" and nxt == "*":
            depth = 1
            i += 2
            while i < n and depth:
                if source[i:i + 2] == "/*":
                    depth += 1
                    i += 2
                elif source[i:i + 2] == "*/":
                    depth -= 1
                    i += 2
                else:
                    i += 1
            if depth:
                raise ValueError(f"{path}: unterminated block comment")
        elif source[i:i + 3] == '"""':
            end = source.find('"""', i + 3)
            if end == -1:
                raise ValueError(f"{path}: unterminated multiline string")
            out.append("\n" * source[i:end].count("\n"))
            i = end + 3
        elif ch == '"':
            i += 1
            closed = False
            while i < n:
                if source[i] == "\\":
                    # Skip escape; \(...) interpolation may contain quotes,
                    # which this simple scanner does not model. The codebase
                    # avoids nested quotes inside interpolations.
                    i += 2
                    continue
                if source[i] == '"':
                    closed = True
                    i += 1
                    break
                if source[i] == "\n":
                    break
                i += 1
            if not closed:
                raise ValueError(f"{path}: unterminated string literal")
            out.append('""')
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def check_file(path: pathlib.Path) -> list[str]:
    problems = []
    source = path.read_text(encoding="utf-8")
    for marker in ("TODO", "FIXME", "XXX"):
        if marker in source:
            problems.append(f"{path.relative_to(ROOT)}: contains {marker}")
    try:
        stripped = strip_strings_and_comments(source, path)
    except ValueError as error:
        return [str(error)]
    stack: list[tuple[str, int]] = []
    for lineno, line in enumerate(stripped.splitlines(), start=1):
        for ch in line:
            if ch in OPENERS:
                stack.append((ch, lineno))
            elif ch in PAIRS:
                if not stack or stack[-1][0] != PAIRS[ch]:
                    problems.append(
                        f"{path.relative_to(ROOT)}:{lineno}: unbalanced {ch!r}"
                    )
                    return problems
                stack.pop()
    for ch, lineno in stack:
        problems.append(f"{path.relative_to(ROOT)}:{lineno}: unclosed {ch!r}")
    return problems


def main() -> int:
    files = sorted(ROOT.rglob("*.swift"))
    if not files:
        print("no Swift files found", file=sys.stderr)
        return 1
    problems: list[str] = []
    for path in files:
        problems.extend(check_file(path))
    for path in files:
        lines = len(path.read_text(encoding="utf-8").splitlines())
        print(f"  {path.relative_to(ROOT)}  ({lines} lines)")
    if problems:
        print("\nPROBLEMS:")
        for problem in problems:
            print(f"  {problem}")
        return 1
    print(f"\nOK: {len(files)} Swift files structurally balanced "
          "(brackets/strings/comments). Not a substitute for swift build.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
