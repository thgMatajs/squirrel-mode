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
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            env={**os.environ, "LC_ALL": "C"},
        ).stdout.strip()
        common = Path(raw)
        if not common.is_absolute():
            common = root / common
        identity = str(canonical(common))
    except OSError as exc:
        fail(f"cannot run git to identify project: {exc}")
    except subprocess.CalledProcessError as exc:
        message = (exc.stderr or "").lower()
        if "not a git repository" in message or "not a git work tree" in message:
            identity = str(root)
        else:
            fail(f"git could not identify project ({exc.returncode}): {message.strip() or 'unknown error'}")
    digest = hashlib.sha256(identity.encode("utf-8")).hexdigest()[:20]
    basename = re.sub(r"[^A-Za-z0-9._-]+", "-", Path(identity).name).strip("-.") or "project"
    slug = f"{basename[:48]}-{digest}"
    return identity, slug


def legacy_hoard_slug(cwd: Path) -> str:
    """Use Claude's slug format with canonical repository-root identity."""
    root = canonical(cwd)
    try:
        raw = subprocess.run(["git", "-C", str(root), "rev-parse", "--git-common-dir"],
                             check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True, env={**os.environ, "LC_ALL": "C"}).stdout.strip()
        common = Path(raw)
        if not common.is_absolute():
            common = root / common
        common = canonical(common)
        resolved = str(common.parent if common.name == ".git" else common)
    except OSError as exc:
        fail(f"cannot run git to identify legacy hoard layer: {exc}")
    except subprocess.CalledProcessError as exc:
        message = (exc.stderr or "").lower()
        if "not a git repository" in message or "not a git work tree" in message:
            resolved = str(root)
        else:
            fail(f"git could not identify legacy hoard layer ({exc.returncode}): {message.strip() or 'unknown error'}")
    base = re.sub(r"[^A-Za-z0-9._-]", "-", Path(resolved).name) or "root"
    try:
        checksum = subprocess.run(["cksum"], input=resolved.encode(), stdout=subprocess.PIPE,
                                  stderr=subprocess.PIPE, check=True).stdout
    except (OSError, subprocess.CalledProcessError) as exc:
        fail(f"cannot compute legacy Claude hoard slug with cksum: {exc}")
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
    if create and not path.exists():
        try:
            path.mkdir(mode=0o700)
        except FileExistsError:
            pass
    if path.is_symlink() or not path.is_dir():
        fail(f"directory does not exist or is not a real directory: {path}")


def safe_owned_tree(path: Path, create: bool = False) -> bool:
    """Validate each squirrel-owned component, top-down, before touching children."""
    home_path = home()
    squirrel_root = home_path / ".squirrel"
    try:
        relative = path.relative_to(squirrel_root)
    except ValueError:
        fail(f"path is outside squirrel state: {path}")
    safe_dir(squirrel_root, create=create)
    current = squirrel_root
    for part in relative.parts:
        current = current / part
        if current.is_symlink():
            fail(f"refusing symlink directory: {current}")
        if not current.exists():
            if not create:
                return False
            current.mkdir(mode=0o700)
        safe_dir(current)
    return True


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
    safe_owned_tree(path, create=create)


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


def atomic_create(path: Path, data: bytes) -> None:
    """Publish a new file without replacing a concurrent/external entry."""
    fd, temp_name = tempfile.mkstemp(prefix=".squirrel-", dir=str(path.parent))
    temp = Path(temp_name)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        os.link(temp, path)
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
    safe_owned_tree(checkpoints, create=True)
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
    safe_owned_tree(hoard, create=True)
    return hoard


def project_layer(cwd: Path) -> tuple[str, Path]:
    # Hoard compatibility follows the established exact-cwd slug. Checkpoints
    # use the repository identity so worktrees share one resume record.
    slug = legacy_hoard_slug(cwd)
    return slug, hoard_root() / "projects" / slug


def validate_title(title: str) -> str:
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in title):
        fail("title must not contain control characters or newlines")
    clean = re.sub(r"[^A-Za-z0-9]+", "-", title.lower()).strip("-")[:60].strip("-")
    if not clean:
        fail("title must contain at least one letter or digit")
    return clean


def yaml_string(value: str, label: str) -> str:
    # Keep the established Claude parser's plain scalar format. Refuse YAML
    # syntax characters instead of quoting them, since the shared shell
    # reader intentionally treats values as literal text.
    if (any(ord(ch) < 32 or ord(ch) == 127 for ch in value)
            or value != value.strip()
            or any(ch in value for ch in ":#[]{}&*!|>'\"%`\\")):
        fail(f"{label} contains characters unsafe for shared plain frontmatter; use simple single-line text")
    return value


def memory_write(args) -> None:
    text = sys.stdin.read().strip()
    if not text:
        fail("memory body cannot be empty")
    if re.search(r"(?i)(api[_ -]?key|password|secret|token)\s*[:=]\s*\S+", text):
        fail("memory appears to contain a credential; remove it before saving")
    title_slug = validate_title(args.title)
    title_value = yaml_string(args.title, "title")
    tags_value = yaml_string(args.tags, "tags")
    source_value = yaml_string(args.source, "source")
    source_date_value = yaml_string(args.source_date, "source date")
    now = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    slug = None
    if args.scope == "global":
        layer = hoard_root() / "global"
    else:
        slug, layer = project_layer(Path(args.cwd))
    safe_owned_tree(layer, create=True)
    filename = f"{now}-{title_slug}.md"
    path = layer / filename
    lock_path = layer / ".codex-write.lock"
    with locked(lock_path):
        recover_supersession(layer)
        if path.exists() or path.is_symlink():
            fail(f"memory already exists: {path}")
        body = (f"---\ntype: {args.type}\nimportance: {args.importance}\ntags: {tags_value}\n"
                f"created: {now}\nlast_used: {now}\nuses: 0\nstatus: active\n"
                f"superseded_by:\ntitle: {title_value}\nsource: {source_value}\nsource_date: {source_date_value}\n---\n\n{text}\n")
        old = None
        revised = None
        if args.supersedes:
            if not re.fullmatch(r"[A-Za-z0-9_-]{1,180}", args.supersedes) or args.supersedes in (".", ".."):
                fail("invalid superseded memory id")
            old = layer / f"{args.supersedes}.md"
            old_meta, _old_body = parse_memory(old)
            old_original = old.read_bytes()
            if old_meta.get("status", "active") != "active":
                fail("superseded memory is not active")
            old_text = old.read_text(encoding="utf-8")
            revised = edit_frontmatter(old_text, {"status": "superseded", "superseded_by": path.stem})
            # Persist a recoverable intent before changing either entry. Recovery
            # finishes the transition under the same lock after interruption.
            journal_path = layer / ".codex-supersession.json"
            journal = {"new": path.name, "new_body": body, "old": old.name,
                       "old_body": revised,
                       "old_before_sha256": hashlib.sha256(old_original).hexdigest(),
                       "new_before": "missing",
                       "new_sha256": hashlib.sha256(body.encode("utf-8")).hexdigest()}
            atomic_replace(journal_path, json.dumps(journal, ensure_ascii=False).encode("utf-8"))
            complete_supersession(layer, journal)
        else:
            atomic_create(path, body.encode("utf-8"))
    print(json.dumps({"path": str(path), "id": path.stem, "scope": args.scope, "project": slug}))


def parse_frontmatter(raw: str) -> tuple[dict[str, str], str, str]:
    match = re.match(r"\A---\n(.*?)\n---\n?(.*)\Z", raw, re.S)
    if not match:
        fail("memory has invalid frontmatter")
    lines = match.group(1).splitlines()
    meta = {}
    for line in lines:
        if ":" in line:
            key, value = line.split(":", 1)
            value = value.strip()
            if value.startswith('"'):
                try:
                    value = json.loads(value)
                except json.JSONDecodeError:
                    pass
            meta[key.strip()] = value
    return meta, match.group(2), match.group(1)


def parse_memory(path: Path) -> tuple[dict[str, str], str]:
    safe_file(path)
    raw = path.read_text(encoding="utf-8")
    meta, body, _frontmatter = parse_frontmatter(raw)
    return meta, body.strip()


def edit_frontmatter(raw: str, fields: dict[str, str]) -> str:
    _meta, body, frontmatter = parse_frontmatter(raw)
    lines = frontmatter.splitlines()
    for key, value in fields.items():
        encoded = yaml_string(value, key)
        found = False
        for index, line in enumerate(lines):
            if re.match(rf"^{re.escape(key)}\s*:", line):
                lines[index] = f"{key}: {encoded}"
                found = True
                break
        if not found:
            lines.append(f"{key}: {encoded}")
    return "---\n" + "\n".join(lines) + "\n---\n" + body


def complete_supersession(layer: Path, journal: dict[str, str]) -> None:
    old = layer / journal["old"]
    new = layer / journal["new"]
    safe_file(old)
    safe_file(new, missing_ok=True)
    current_old = old.read_bytes()
    desired_old = journal["old_body"].encode("utf-8")
    before = journal["old_before_sha256"]
    if hashlib.sha256(current_old).hexdigest() not in (before, hashlib.sha256(desired_old).hexdigest()):
        fail(f"supersession recovery conflict at {old}; preserve the journal and resolve manually")
    # Mark old inactive first; if interrupted, journal recovery completes the
    # replacement before search/read exposes this layer again.
    if current_old != desired_old:
        atomic_replace(old, desired_old)
    new_data = journal["new_body"].encode("utf-8")
    if new.exists():
        if hashlib.sha256(new.read_bytes()).hexdigest() != journal["new_sha256"]:
            fail(f"supersession recovery conflict at {new}; preserve the journal and resolve manually")
    else:
        atomic_create(new, new_data)
    journal_path = layer / ".codex-supersession.json"
    safe_file(journal_path)
    journal_path.unlink()


def recover_supersession(layer: Path) -> None:
    journal_path = layer / ".codex-supersession.json"
    if not journal_path.exists() and not journal_path.is_symlink():
        return
    safe_file(journal_path)
    try:
        journal = json.loads(journal_path.read_text(encoding="utf-8"))
        if set(journal) != {"new", "new_body", "old", "old_body", "old_before_sha256", "new_before", "new_sha256"}:
            raise ValueError("unexpected journal fields")
        if journal["new_before"] != "missing" or hashlib.sha256(journal["new_body"].encode("utf-8")).hexdigest() != journal["new_sha256"]:
            raise ValueError("invalid journal body hash")
        for item in (journal["new"], journal["old"]):
            if not re.fullmatch(r"[A-Za-z0-9_-]{1,180}\.md", item):
                raise ValueError("invalid journal filename")
        # Validate both before applying either side.
        safe_file(layer / journal["old"])
        safe_file(layer / journal["new"], missing_ok=True)
        complete_supersession(layer, journal)
    except (OSError, UnicodeError, ValueError, KeyError, TypeError) as exc:
        fail(f"supersession recovery required; preserve {journal_path} and resolve it manually: {exc}")


def search(args) -> None:
    root = hoard_root()
    layers = [] if args.scope == "project" else [("global", root / "global")]
    if args.scope in ("project", "both"):
        if not args.cwd:
            if args.scope == "project":
                fail("project search needs --cwd")
        else:
            slug, path = project_layer(Path(args.cwd))
            layers.append((f"project:{slug}", path))
    terms = [x.lower() for x in re.findall(r"[\w-]+", args.query) if len(x) > 1]
    ranked = []
    for layer_name, folder in layers:
        if not safe_owned_tree(folder):
            continue
        with locked(folder / ".codex-write.lock"):
            recover_supersession(folder)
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
    # IDs are filename segments, never paths; dot and dot-dot are invalid.
    if not re.fullmatch(r"[A-Za-z0-9_-]{1,180}", args.id) or args.id in (".", ".."):
        fail("invalid memory id")
    if args.scope == "global":
        folder = root / "global"
    else:
        if not args.cwd:
            fail("project read needs --cwd")
        _slug, folder = project_layer(Path(args.cwd))
    if not safe_owned_tree(folder):
        fail(f"memory layer does not exist: {folder}")
    with locked(folder / ".codex-write.lock"):
        recover_supersession(folder)
        path = folder / f"{args.id}.md"
        meta, body = parse_memory(path)
    # Reading is deliberately read-only: Claude and external writers do not share this lock.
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
