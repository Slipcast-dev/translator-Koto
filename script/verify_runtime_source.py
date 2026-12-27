#!/usr/bin/env python3
"""Проверить закреплённое дерево llama.cpp даже в source archive без .git."""
from __future__ import annotations
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main() -> None:
    """Сверяется каждый включённый файл; дополнительные файлы тоже отвергаются."""
    source = ROOT / "ThirdParty/llama.cpp"
    manifest = json.loads((ROOT / "ThirdParty/llama-source-files.json").read_text())
    lock = json.loads((ROOT / "ThirdParty/llama-lock.json").read_text())
    commit = lock["commit"]
    if not re.fullmatch(r"[0-9a-f]{40}", commit) or manifest["commit"] != commit:
        raise RuntimeError("Source lock differs")
    # В архиве Git отсутствует. В checkout сверяем и индекс проекта, и HEAD подмодуля.
    if (ROOT / ".git").exists():
        gitlink = subprocess.check_output(
            ["git", "ls-files", "--stage", "--", "ThirdParty/llama.cpp"], cwd=ROOT, text=True,
        ).strip()
        if gitlink != f"160000 {commit} 0\tThirdParty/llama.cpp":
            raise RuntimeError("llama.cpp gitlink differs from source lock")
    if (source / ".git").exists():
        checkout = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=source, text=True).strip()
        if checkout != commit:
            raise RuntimeError("llama.cpp checkout differs from source lock")
    actual: dict[str, str] = {}
    for path in source.rglob("*"):
        relative = path.relative_to(source)
        # Finder создаёт .DS_Store при просмотре папки; это метаданные интерфейса, не исходники runtime.
        if path.name == ".DS_Store" or ".git" in relative.parts or path.suffix in {".key", ".p12", ".pfx", ".gguf", ".partial", ".env"}:
            continue
        if path.is_symlink():
            raise RuntimeError("Unexpected source symlink")
        if path.is_file():
            actual[str(relative)] = hashlib.sha256(path.read_bytes()).hexdigest()
    if actual != manifest["files"]:
        raise RuntimeError("Runtime source tree SHA-256 differs from reviewed archive")
    print(json.dumps({"status": "passed", "source_files": len(actual), "commit": manifest["commit"]}))


if __name__ == "__main__":
    main()
