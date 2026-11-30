#!/usr/bin/env python3
# <!-- GENERATED FILE. Source: targets/codex/runtime/squirrel.py; copied by targets/codex/install.sh -->
"""Safe local state operations for squirrel-mode's explicit Codex skills."""
from __future__ import annotations

import argparse
import datetime as dt
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time


class StateError(Exception):
    pass


def fail(message: str) -> None:
    raise StateError(message)


def canonical(path: Path) -> Path:
    try:
        return path.expanduser().resolve(strict=True)
    except OSError as exc:
        fail(f"cannot resolve project path {path}: {exc}")


def project_identity(cwd: Path) -> tuple[str, str]:
    root = canonical(cwd)
    try:
        raw = subprocess.run(
            ["git", "-C", str(root), "rev-parse", "--git-common-dir"],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        ).stdout.strip()
        common = Path(raw)
        if not common.is_absolute():
            common = root / common
        identity = str(canonical(common))
    except (OSError, subprocess.CalledProcessError, StateError):
        identity = str(root)
    digest = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:20]
    basename = re.sub(r"[^A-Za-z0-9._-]+", "-", Path(identity).name).strip("-.") or "project"
    slug = f"{basename[:48]}-{digest}"
    return identity, slug


def legacy_hoard_slug(cwd: Path) -> str:
    """Use Claude's slug format with canonical repository-root identity."""
    root = canonical(cwd)
    try:
        raw = subprocess.run(["git", "-C", str(root), "rev-parse", "--git-common-dir"],
                             check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                             text=True).stdout.strip()
        common = Path(raw)
        if not common.is_absolute():
            common = root / common
        common = canonical(common)
        resolved = str(common.parent if common.name == ".git" else common)
    except (OSError, subprocess.CalledProcessError, StateError):
        resolved = str(root)
    base = re.sub(r"[^A-Za-z0-9._-]", "-", Path(resolved).name) or "root"
    checksum = subprocess.run(["cksum"], input=resolved.encode(), stdout=subprocess.PIPE, check=True).stdout
    crc = checksum.decode("ascii").split()[0]
    return f"{base}-{crc}"


def home() -> Path:
    value = os.environ.get("HOME")
    if not value:
        fail("HOME is not set")
    return Path(value).expanduser().absolute()


def safe_dir(path: Path, create: bool = False) -> None:
    if path.is_symlink():
        fail(f"refusing symlink directory: {path}")
    if create:
        path.mkdir(mode=0o700, parents=True, exist_ok=True)
    if not path.is_dir():
        fail(f"directory does not exist or is not a directory: {path}")


def safe_file(path: Path, missing_ok: bool = False) -> os.stat_result | None:
    try:
        st = path.lstat()
    except FileNotFoundError:
        if missing_ok:
            return None
        fail(f"file does not exist: {path}")
    if path.is_symlink() or not path.is_file():
        fail(f"refusing non-regular file or symlink: {path}")
    if st.st_nlink != 1:
        fail(f"refusing hard-linked file: {path}")
    return st


def safe_tree_dir(path: Path, create: bool = False) -> None:
    # Check each owned component before creating or reading beneath it.
    for part in (path,):
        safe_dir(part, create=create)


def read_revision(path: Path) -> tuple[str, str | None, float | None]:
    safe_file(path, missing_ok=True)
    if not path.exists():
        return "missing", None, None
    data = path.read_bytes()
    return hashlib.sha256(data).hexdigest(), data.decode("utf-8"), path.stat().st_mtime


def atomic_replace(path: Path, data: bytes) -> None:
    safe_file(path, missing_ok=True)
    fd, temp_name = tempfile.mkstemp(prefix=".squirrel-", dir=str(path.parent))
    temp = Path(temp_name)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        safe_file(path, missing_ok=True)
        os.replace(temp, path)
        dir_fd = os.open(path.parent, os.O_RDONLY)
        try:
            os.fsync(dir_fd)
        finally:
            os.close(dir_fd)
    finally:
        try:
            temp.unlink()
        except FileNotFoundError:
            pass


class locked:
    def __init__(self, path: Path):
        self.path = path
        self.fd: int | None = None

    def __enter__(self):
        safe_file(self.path, missing_ok=True)
        flags = os.O_CREAT | os.O_RDWR
        if hasattr(os, "O_NOFOLLOW"):
            flags |= os.O_NOFOLLOW
        self.fd = os.open(self.path, flags, 0o600)
        st = os.fstat(self.fd)
        if not os.path.isfile(self.path) or st.st_nlink != 1:
            os.close(self.fd)
            self.fd = None
            fail(f"refusing unsafe lock file: {self.path}")
        fcntl.flock(self.fd, fcntl.LOCK_EX)
        return self

    def __exit__(self, *_exc):
        assert self.fd is not None
        fcntl.flock(self.fd, fcntl.LOCK_UN)
        os.close(self.fd)


def checkpoint_path(cwd: Path) -> tuple[Path, str]:
    identity, slug = project_identity(cwd)
    root = home() / ".squirrel"
    checkpoints = root / "checkpoints"
    safe_dir(root, create=True)
    safe_dir(checkpoints, create=True)
    return checkpoints / f"codex-{slug}.md", identity


def checkpoint_show(args) -> None:
    path, identity = checkpoint_path(Path(args.cwd))
    revision, body, mtime = read_revision(path)
    stale = bool(mtime and time.time() - mtime > args.max_age_days * 86400)
    print(json.dumps({"path": str(path), "identity": identity, "revision": revision,
                      "body": body, "stale": stale,
                      "age_days": None if mtime is None else round((time.time()-mtime)/86400, 1)}, ensure_ascii=False))


def checkpoint_write(args) -> None:
    path, _identity = checkpoint_path(Path(args.cwd))
    lock_path = path.with_suffix(path.suffix + ".lock")
    content = sys.stdin.buffer.read()
    if not content.endswith(b"\n"):
        content += b"\n"
    if len(content) > 100_000:
        fail("checkpoint exceeds 100 KB")
    content.decode("utf-8")
    with locked(lock_path):
        current, _body, _mtime = read_revision(path)
        if current != args.expected:
            fail(f"checkpoint changed since it was read (expected {args.expected}, found {current}); preserve both versions and retry")
        atomic_replace(path, content)
    print(json.dumps({"path": str(path), "revision": hashlib.sha256(content).hexdigest()}))


def hoard_root() -> Path:
    root = home() / ".squirrel"
    hoard = root / "hoard"
    safe_dir(root, create=True)
    safe_dir(hoard, create=True)
    return hoard


def project_layer(cwd: Path) -> tuple[str, Path]:
    # Hoard compatibility follows the established exact-cwd slug. Checkpoints
    # use the repository identity so worktrees share one resume record.
    slug = legacy_hoard_slug(cwd)
    return slug, hoard_root() / "projects" / slug


def validate_title(title: str) -> str:
    clean = re.sub(r"[^A-Za-z0-9]+", "-", title.lower()).strip("-")[:60].strip("-")
    if not clean:
        fail("title must contain at least one letter or digit")
    return clean


def memory_write(args) -> None:
    text = sys.stdin.read().strip()
    if not text:
        fail("memory body cannot be empty")
    if re.search(r"(?i)(api[_ -]?key|password|secret|token)\s*[:=]\s*\S+", text):
        fail("memory appears to contain a credential; remove it before saving")
    now = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    slug = None
    if args.scope == "global":
        layer = hoard_root() / "global"
    else:
        slug, layer = project_layer(Path(args.cwd))
    safe_dir(layer.parent, create=True)
    safe_dir(layer, create=True)
    title_slug = validate_title(args.title)
    filename = f"{now}-{title_slug}.md"
    path = layer / filename
    lock_path = layer / ".codex-write.lock"
    with locked(lock_path):
        if path.exists() or path.is_symlink():
            fail(f"memory already exists: {path}")
        body = (f"---\ntype: {args.type}\nimportance: {args.importance}\ntags: {args.tags}\n"
                f"created: {now}\nlast_used: {now}\nuses: 0\nstatus: active\n"
                f"superseded_by:\ntitle: {args.title}\nsource: {args.source}\nsource_date: {args.source_date}\n---\n\n{text}\n")
        atomic_replace(path, body.encode("utf-8"))
        if args.supersedes:
            old = layer / f"{args.supersedes}.md"
            safe_file(old)
            old_text = old.read_text(encoding="utf-8")
            if not re.search(r"(?m)^status:\s*active\s*$", old_text):
                fail("superseded memory is not active; new memory was saved but old one was not changed")
            revised = re.sub(r"(?m)^status:\s*active\s*$", "status: superseded", old_text, count=1)
            revised = re.sub(r"(?m)^superseded_by:\s*.*$", f"superseded_by: {path.stem}", revised, count=1)
            atomic_replace(old, revised.encode("utf-8"))
    print(json.dumps({"path": str(path), "id": path.stem, "scope": args.scope, "project": slug}))


def parse_memory(path: Path) -> tuple[dict[str, str], str]:
    safe_file(path)
    raw = path.read_text(encoding="utf-8")
    match = re.match(r"\A---\n(.*?)\n---\n?(.*)\Z", raw, re.S)
    if not match:
        fail(f"memory has invalid frontmatter: {path}")
    meta = {}
    for line in match.group(1).splitlines():
        if ":" in line:
            key, value = line.split(":", 1)
            meta[key.strip()] = value.strip()
    return meta, match.group(2).strip()


def search(args) -> None:
    root = hoard_root()
    layers = [("global", root / "global")]
    if args.scope in ("project", "both"):
        if not args.cwd:
            if args.scope == "project":
                fail("project search needs --cwd; global scope was not searched as a substitute")
        else:
            slug, path = project_layer(Path(args.cwd))
            layers.append((f"project:{slug}", path))
    terms = [x.lower() for x in re.findall(r"[\w-]+", args.query) if len(x) > 1]
    ranked = []
    for layer_name, folder in layers:
        if folder.is_symlink():
            fail(f"refusing symlink memory layer: {folder}")
        if not folder.is_dir():
            continue
        for path in folder.glob("*.md"):
            meta, body = parse_memory(path)
            if meta.get("status", "active") != "active" and not args.all:
                continue
            haystack = " ".join((meta.get("title", ""), meta.get("tags", ""), body)).lower()
            score = sum(haystack.count(term) for term in terms) if terms else 1
            if score:
                ranked.append((score, layer_name, path, meta, body))
    ranked.sort(key=lambda row: (-row[0], row[3].get("title", "").lower(), row[2].name))
    results = [{"id": row[2].stem, "scope": row[1], "score": row[0],
                "type": row[3].get("type", "reference"), "title": row[3].get("title", ""),
                "snippet": row[4][:180]} for row in ranked[:args.limit]]
    print(json.dumps({"results": results, "truncated": len(ranked) > args.limit}, ensure_ascii=False))


def memory_read(args) -> None:
    root = hoard_root()
    if args.scope == "global":
        path = root / "global" / f"{args.id}.md"
    else:
        if not args.cwd:
            fail("project read needs --cwd")
        _slug, folder = project_layer(Path(args.cwd))
        path = folder / f"{args.id}.md"
    # IDs are filenames, not paths.
    if not re.fullmatch(r"[A-Za-z0-9._-]{1,180}", args.id):
        fail("invalid memory id")
    lock_path = path.parent / ".codex-write.lock"
    with locked(lock_path):
        meta, body = parse_memory(path)
        try:
            uses = int(meta.get("uses", "0"))
        except ValueError:
            uses = 0
        updated = re.sub(r"(?m)^uses:\s*.*$", f"uses: {uses + 1}", path.read_text(encoding="utf-8"), count=1)
        stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
        updated = re.sub(r"(?m)^last_used:\s*.*$", f"last_used: {stamp}", updated, count=1)
        atomic_replace(path, updated.encode("utf-8"))
    print(json.dumps({"id": args.id, "title": meta.get("title", ""), "type": meta.get("type", "reference"),
                      "body": body, "path": str(path)}, ensure_ascii=False))


def parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest="command", required=True)
    identity = sub.add_parser("identity")
    identity.add_argument("--cwd", default=os.getcwd())
    identity.set_defaults(run=lambda a: print(json.dumps(dict(zip(("identity", "slug"), project_identity(Path(a.cwd)))))))
    show = sub.add_parser("checkpoint-show")
    show.add_argument("--cwd", default=os.getcwd())
    show.add_argument("--max-age-days", type=int, default=14)
    show.set_defaults(run=checkpoint_show)
    write = sub.add_parser("checkpoint-write")
    write.add_argument("--cwd", default=os.getcwd())
    write.add_argument("--expected", required=True)
    write.set_defaults(run=checkpoint_write)
    memory = sub.add_parser("memory-write")
    memory.add_argument("--scope", choices=("global", "project"), required=True)
    memory.add_argument("--cwd", default=os.getcwd())
    memory.add_argument("--title", required=True)
    memory.add_argument("--type", choices=("feedback", "decision", "episode", "reference"), required=True)
    memory.add_argument("--importance", type=int, choices=range(1, 6), default=3)
    memory.add_argument("--tags", default="")
    memory.add_argument("--source", required=True)
    memory.add_argument("--source-date", required=True)
    memory.add_argument("--supersedes")
    memory.set_defaults(run=memory_write)
    find = sub.add_parser("search")
    find.add_argument("--scope", choices=("global", "project", "both"), default="both")
    find.add_argument("--cwd", default=os.getcwd())
    find.add_argument("--query", default="")
    find.add_argument("--limit", type=int, choices=range(1, 11), default=5)
    find.add_argument("--all", action="store_true")
    find.set_defaults(run=search)
    read = sub.add_parser("memory-read")
    read.add_argument("--scope", choices=("global", "project"), required=True)
    read.add_argument("--cwd", default=os.getcwd())
    read.add_argument("--id", required=True)
    read.set_defaults(run=memory_read)
    return p


def main() -> int:
    try:
        args = parser().parse_args()
        args.run(args)
        return 0
    except (StateError, OSError, UnicodeError) as exc:
        print(f"squirrel: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
