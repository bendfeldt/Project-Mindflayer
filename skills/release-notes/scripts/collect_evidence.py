#!/usr/bin/env python3
"""Map release tasks to changed folders and extract per-task change evidence.

Read-only: runs git plumbing against a diff range and writes JSON. It never
writes to the work tracker and never formats prose — describing the change is
the agent's job, this only supplies verifiable facts.

Usage:
    collect_evidence.py --base origin/main --head origin/releases/rel_1 \
      --out evidence.json [--tasks tasks.json] [--repo .] [--mapping-only]

When --tasks is omitted, evidence is keyed by deployable folder so descriptions
can be prepared before child tasks exist. When supplied, tasks.json is either a
list of {"id", "title"} objects or an Azure DevOps batch response.

Folder conventions — item suffixes, task title prefixes and the merge-commit
subject pattern — come from the repo's release-notes config when --config is
given, and from the built-in defaults otherwise, so the script still runs
standalone.

Exit codes:
    0  every task mapped to exactly one folder
    2  mapping failed (ambiguous or unmatched) — details on stdout
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from collections import Counter, defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from config import (  # noqa: E402
    DEFAULT_ITEM_SUFFIXES, DEFAULT_MERGE_PATTERNS, DEFAULT_TITLE_PREFIXES,
    DEFAULT_TASK_TITLE_PREFIXES,
    asset_rule_problems, configure_stdio, effective_config, read_json, run_capture,
    write_json,
)

EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"
_DBT_REF = re.compile(r"""\bref\(\s*(?:['"][^'"]+['"]\s*,\s*)?['"]([^'"]+)['"]""")


class Conventions:
    """Repo-specific mapping rules, resolved once and passed explicitly."""

    def __init__(self, cfg: dict | None = None) -> None:
        cfg = cfg or {}
        self.item_suffixes = tuple(cfg.get("item_suffixes") or DEFAULT_ITEM_SUFFIXES)
        self.title_prefixes = {
            k.casefold(): v
            for k, v in (cfg.get("title_prefixes") or DEFAULT_TITLE_PREFIXES).items()
        }
        self.task_title_prefixes = (
            cfg.get("task_title_prefixes") or DEFAULT_TASK_TITLE_PREFIXES
        )
        patterns = cfg.get("merge_commit_patterns") or DEFAULT_MERGE_PATTERNS["ado"]
        self.merge_patterns = [re.compile(p) for p in patterns]
        self.child_types = cfg.get("child_types") or []
        problems = asset_rule_problems(cfg.get("asset_rules"))
        if problems:
            raise SystemExit("invalid asset_rules: " + "; ".join(problems))
        self.asset_rules = [
            {**rule, "regex": re.compile(rule["pattern"])}
            for rule in cfg.get("asset_rules") or []
        ]

    def match_merge(self, subject: str) -> tuple[str | None, str]:
        """-> (pr_number, title). Falls back to the raw subject when unmatched."""
        for pattern in self.merge_patterns:
            m = pattern.match(subject)
            if m:
                groups = m.groupdict()
                return groups.get("pr"), (groups.get("title") or subject).strip()
        return None, subject

    def item_folder(self, path: str) -> str | None:
        """Longest prefix of path that names a deployable item folder."""
        parts = path.split("/")
        for i, part in enumerate(parts):
            if part.endswith(self.item_suffixes):
                return "/".join(parts[: i + 1])
        return None

    def group_key(self, path: str) -> str:
        return self.item_folder(path) or "/".join(path.split("/")[:2])

    def match_asset(self, *paths: str | None) -> tuple[dict, re.Match] | None:
        """First asset rule matching the new path, else the old path of a move or delete."""
        for path in paths:
            if not path:
                continue
            for rule in self.asset_rules:
                match = rule["regex"].match(path)
                if match:
                    return rule, match
        return None

    @staticmethod
    def asset_task(rule: dict, match: re.Match, asset: str) -> tuple[str, str]:
        """-> (task key, title), e.g. ('solution/a/model/sales', 'Model: a/sales')."""
        root = match.group("root").strip("/")
        groups = match.groupdict()
        owner = groups.get("solution") or Path(root).name
        kind = str(rule["kind"]).strip()
        return f"{root}/{kind.casefold()}/{asset}", f"{kind}: {owner}/{asset}"

    def parse_title(self, title: str) -> tuple[str | None, str]:
        """'Report: Sales/Attendance' -> ('.Report', 'Attendance')."""
        kind_suffix = None
        rest = title
        if ":" in title:
            kind, tail = title.split(":", 1)
            suffix = self.title_prefixes.get(kind.strip().casefold())
            if suffix:
                kind_suffix, rest = suffix, tail
        return kind_suffix, rest.strip().split("/")[-1].strip()

    def task_titles(self, folders: set[str]) -> dict[str, str]:
        """Build deterministic, shortest-unique titles for deployable folders."""
        titles: dict[str, str] = {}
        by_suffix: dict[str, list[str]] = defaultdict(list)
        for folder in sorted(folders):
            suffix = next((s for s in self.item_suffixes if folder.endswith(s)), None)
            if suffix is None:
                raise SystemExit(f"cannot generate task title for unrecognized folder: {folder}")
            by_suffix[suffix].append(folder)

        for suffix, peers in by_suffix.items():
            prefix = self.task_title_prefixes.get(suffix)
            if not prefix:
                raise SystemExit(
                    f"missing task_title_prefixes entry for item suffix {suffix}"
                )
            paths = {
                folder: folder[: -len(suffix)].strip("/").split("/")
                for folder in peers
            }
            for folder, parts in paths.items():
                selected = parts
                for width in range(1, len(parts) + 1):
                    candidate = "/".join(parts[-width:]).casefold()
                    matches = sum(
                        "/".join(other[-width:]).casefold() == candidate
                        for other in paths.values()
                        if len(other) >= width
                    )
                    if matches == 1:
                        selected = parts[-width:]
                        break
                titles[folder] = f"{prefix}: {'/'.join(selected)}"
        return titles


def repo_root(explicit: Path | None) -> Path:
    if explicit is not None:
        return explicit.resolve()
    proc = run_capture(["git", "rev-parse", "--show-toplevel"])
    if proc.returncode != 0:
        raise SystemExit("not inside a git repository — pass --repo <path>")
    return Path(proc.stdout.strip())


class Git:
    def __init__(self, repo: Path, base: str, head: str, conv: Conventions) -> None:
        self.repo = repo
        self.range = f"{base}...{head}"
        self.base = base
        self.head = head
        self.conv = conv

    def run(self, *args: str, allow_fail: bool = False) -> str:
        proc = run_capture(
            ["git", "-c", "core.quotepath=false", *args], cwd=self.repo
        )
        if proc.returncode != 0:
            if allow_fail:
                return ""
            raise SystemExit(f"git {' '.join(args)} failed: {proc.stderr.strip()}")
        return proc.stdout

    def changed(self, pathspec: str | None = None) -> list[tuple[str, str, str | None]]:
        """(status, path, old_path) for every file changed in the range."""
        args = ["diff", "--name-status", "-M", "-z", self.range]
        if pathspec is not None:
            args += ["--", pathspec]
        tokens = self.run(*args).split("\0")
        out: list[tuple[str, str, str | None]] = []
        i = 0
        while i < len(tokens) and tokens[i]:
            status = tokens[i]
            if status[0] in ("R", "C"):
                out.append((status, tokens[i + 2], tokens[i + 1]))
                i += 3
            else:
                out.append((status, tokens[i + 1], None))
                i += 2
        return out

    def commits(self, *paths: str) -> list[dict]:
        out = self.run("log", "--format=%H\x1f%s", f"{self.base}..{self.head}", "--", *paths)
        rows = []
        for line in out.splitlines():
            if not line.strip():
                continue
            sha, subject = line.split("\x1f", 1)
            pr, text = self.conv.match_merge(subject)
            rows.append({"sha": sha[:8], "subject": subject, "pr": pr, "text": text})
        return rows

    def contributions(self, *paths: str) -> list[dict]:
        """Changed lines in `paths`, credited to the PR (or direct commit) that brought them.

        Walks first-parent history, so a PR merge or squash counts once with
        its whole diff. A merge whose second parent holds other PR merges (a
        branch sync) is opened up, so the inner PRs get the credit instead.
        Work that is already in the base branch is credited to nobody.

        Returns:
            [{"pr": N} or {"sha", "email"}, plus "lines" and "order"], where
            order 0 is the newest change.
        """
        out: list[dict] = []
        self._credit(f"{self.base}..{self.head}", paths, out, depth=0)
        return out

    def _credit(self, rng: str, paths: tuple[str, ...], out: list[dict], depth: int) -> None:
        log = self.run("log", "--first-parent", "--format=%H\x1f%P\x1f%ae\x1f%s",
                       rng, f"^{self.base}", "--", *paths)
        for line in log.splitlines():
            if not line.strip():
                continue
            sha, parents, email, subject = line.split("\x1f", 3)
            parents = parents.split()
            # shortcut: sync merges open up 3 levels deep; raise it if releases nest deeper.
            if len(parents) == 2 and depth < 3 and any(
                self.conv.match_merge(s)[0]
                for s in self.run("log", "--first-parent", "--format=%s",
                                  f"{parents[0]}..{parents[1]}", f"^{self.base}",
                                  "--", *paths).splitlines()
            ):
                self._credit(f"{parents[0]}..{parents[1]}", paths, out, depth + 1)
                continue
            pr = self.conv.match_merge(subject)[0]
            who = {"pr": pr} if pr else {"sha": sha, "email": email}
            if len(parents) == 2 and self._brings_base_work(*parents, paths):
                # The merge's diff also holds released work, so count its own commits.
                own: list[dict] = []
                self._credit(f"{parents[0]}..{parents[1]}", paths, own, depth + 1)
                if own:
                    lines = sum(item["lines"] for item in own)
                    out.append({**who, "lines": lines, "order": len(out)})
                continue
            first = parents[0] if parents else EMPTY_TREE
            lines = 0
            for row in self.run("diff", "--numstat", "-M", first, sha,
                                "--", *paths).splitlines():
                added, deleted = row.split("\t")[:2]
                lines += sum(int(n) for n in (added, deleted) if n.isdigit())
            out.append({**who, "lines": lines, "order": len(out)})

    def _brings_base_work(self, first: str, second: str, paths: tuple[str, ...]) -> bool:
        """Whether merging `second` into `first` adds commits the base branch already has."""
        shared = self.run("merge-base", second, self.base).strip()
        return bool(self.run("rev-list", "-n1", shared, f"^{first}", "--", *paths).strip())

    def diff(self, *paths: str) -> str:
        return self.run("diff", "-M", self.range, "--", *paths)

    def show(self, ref: str, path: str) -> str:
        return self.run("show", f"{ref}:{path}", allow_fail=True)


# --------------------------------------------------------------------- mapping

Change = tuple[str, str, "str | None"]


def assign_assets(git: Git, conv: Conventions,
                  changed: list[Change]) -> dict[str, dict]:
    """Group changed files into asset-level tasks using the configured asset_rules.

    A file matches on its new path, or on its old path when it was moved away
    or deleted, so removals and renames still land on the asset they belonged
    to. A `dbt_ref` rule attaches the file to the single model it `ref()`s;
    with no ref, or several, the file stays with its folder-level task.
    Two assets with the same title stop the run: their Tasks would collide.

    Returns:
        task key -> {"title", "files"} for every asset with at least one file.
    """
    assets: dict[str, dict] = {}
    keys_by_title: dict[str, str] = {}
    for status, path, old in changed:
        found = conv.match_asset(path, old)
        if found is None:
            continue
        rule, match = found
        if rule.get("resolve") == "dbt_ref":
            ref = git.show(git.head, path) or git.show(git.base, old or path)
            names = set(_DBT_REF.findall(ref))
            if len(names) != 1:
                continue
            asset = names.pop()
        else:
            asset = match.group("asset")
        key, title = conv.asset_task(rule, match, asset)
        other = keys_by_title.setdefault(title.casefold(), key)
        if other != key:
            raise SystemExit(
                f"asset_rules give {other} and {key} the same title '{title}'; "
                "add a (?P<solution>...) group that tells them apart"
            )
        entry = assets.setdefault(key, {"title": title, "files": []})
        entry["files"].append((status, path, old))
    return assets


def load_tasks(path: Path, child_types: list[str]) -> list[dict]:
    """Load child tasks, filtering by tracker item type and deduplicating by id.

    Children merged from several parents can overlap, and an epic's children are
    parents rather than tasks — neither maps to a folder. An empty `child_types`
    keeps every child, which is what GitHub sub-issues need.
    """
    raw = read_json(path)
    if isinstance(raw, dict) and "value" in raw:
        items = raw["value"]
    elif isinstance(raw, dict) and "tasks" in raw:
        items = raw["tasks"]
    else:
        items = raw
    if not isinstance(items, list):
        raise SystemExit(f"expected a task list in {path}")
    tasks: dict[str, dict] = {}
    dropped: list[str] = []
    for it in items:
        fields = it.get("fields", {})
        item_type = fields.get("System.WorkItemType", it.get("type"))
        if child_types and item_type not in child_types:
            dropped.append(f"{it['id']} ({item_type})")
            continue
        tid = str(it["id"])
        tasks[tid] = {
            "id": tid,
            "title": fields.get("System.Title", it.get("title")),
            "has_description": bool(fields.get("System.Description")
                                    or it.get("description")
                                    or it.get("has_description") or ""),
            "state": fields.get("System.State", it.get("state")),
            "url": it.get("url"),
        }
    if dropped:
        print(f"skipped (type not in {child_types}): {', '.join(dropped)}")
    return sorted(tasks.values(), key=lambda t: int(t["id"]))


def map_tasks(tasks: list[dict], folders: set[str], conv: Conventions,
              titles: dict[str, str] | None = None) -> tuple[dict[str, str], list[str]]:
    """Map existing tasks to folders: exact generated title first, then the title's leaf name."""
    by_title = {title.casefold(): folder for folder, title in (titles or {}).items()}
    mapping: dict[str, str] = {}
    problems: list[str] = []
    for task in tasks:
        exact = by_title.get(str(task["title"] or "").strip().casefold())
        if exact:
            mapping[task["id"]] = exact
            continue
        suffix, name = conv.parse_title(task["title"])
        cands = []
        for folder in folders:
            base = Path(folder).name
            if suffix:
                if not base.endswith(suffix):
                    continue
                base = base[: -len(suffix)]
            if base.casefold() == name.casefold():
                cands.append(folder)
        if len(cands) == 1:
            mapping[task["id"]] = cands[0]
        else:
            problems.append(
                f"{task['id']} '{task['title']}' -> "
                + (f"{len(cands)} candidates: {sorted(cands)}" if cands else "no match")
            )
    return mapping, problems


# -------------------------------------------------------------------- evidence

def model_evidence(git: Git, folder: str, files) -> dict:
    d = git.diff(folder)
    lines = d.splitlines()
    ev: dict = {}

    def added_removed(pattern: str) -> tuple[list[str], list[str]]:
        add, rem = [], []
        for line in lines:
            m = re.match(pattern, line)
            if m:
                name = m.group(2) or m.group(3)
                (add if m.group(1) == "+" else rem).append(name)
        return sorted(set(add) - set(rem)), sorted(set(rem) - set(add))

    ev["measures_added"], ev["measures_removed"] = added_removed(
        r"^([+-])\s*measure\s+(?:'([^']+)'|(\S+))")
    ev["columns_added"], ev["columns_removed"] = added_removed(
        r"^([+-])\s*column\s+(?:'([^']+)'|(\S+))")

    ref_a, ref_r = [], []
    for line in lines:
        m = re.match(r"^([+-])ref table\s+'?([^'\n]+?)'?$", line)
        if m:
            (ref_a if m.group(1) == "+" else ref_r).append(m.group(2))
    ev["ref_tables_added"] = sorted(set(ref_a) - set(ref_r))
    ev["ref_tables_removed"] = sorted(set(ref_r) - set(ref_a))

    source_lines = [
        line for line in lines
        if line.startswith(("+", "-")) and not line.startswith(("+++", "---"))
        and re.search(r"(partition |Sql\.Databases?|Schema=|Item=|mode:|expression |dataSource|Source\s*=)", line)
    ]
    ev["source_lines"] = [line.strip()[:200] for line in source_lines[:80]]

    def scan(sign: str, pattern: str) -> list[str]:
        return sorted({
            m if isinstance(m, str) else ".".join(m)
            for line in source_lines if line.startswith(sign)
            for m in re.findall(pattern, line)
        })

    ev["servers_added"] = scan("+", r'Sql\.Databases?\("([^"]+)"')
    ev["servers_removed"] = scan("-", r'Sql\.Databases?\("([^"]+)"')
    ev["databases_added"] = scan("+", r'Sql\.Database\("[^"]+","?([^",]+)"?')
    ev["databases_removed"] = scan("-", r'Sql\.Database\("[^"]+","?([^",]+)"?')
    ev["schemas_added"] = scan("+", r'Schema="([^"]+)",\s*Item="([^"]+)"')
    ev["schemas_removed"] = scan("-", r'Schema="([^"]+)",\s*Item="([^"]+)"')

    ev["relationships_changed"] = any("relationships.tmdl" in p for _, p, _ in files)
    ev["tables"] = {
        "added": sorted(Path(p).stem for s, p, _ in files if s[0] == "A" and "/tables/" in p),
        "modified": sorted(Path(p).stem for s, p, _ in files if s[0] == "M" and "/tables/" in p),
        "deleted": sorted(Path(p).stem for s, p, _ in files if s[0] == "D" and "/tables/" in p),
        "renamed": sorted([Path(o).stem, Path(p).stem] for s, p, o in files
                          if s[0] == "R" and o and "/tables/" in p),
    }
    return ev


def report_evidence(git: Git, folder: str, files) -> dict:
    pages: dict[str, dict] = defaultdict(lambda: {"status": set(), "visuals": Counter()})
    other: list[str] = []
    for status, path, _old in files:
        m = re.search(r"/definition/pages/([0-9a-f]{8,})/", path)
        if not m:
            other.append(f"{status} {Path(path).name}")
            continue
        page = pages[m.group(1)]
        if path.endswith("/page.json"):
            page["status"].add(status[0])
            page["page_json"] = path
        elif "/visuals/" in path:
            page["visuals"][status[0]] += 1

    resolved = {}
    for guid, page in pages.items():
        page_json = page.get("page_json") or f"{folder}/definition/pages/{guid}/page.json"
        name = None
        for ref in (git.head, git.base):
            raw = git.show(ref, page_json)
            if raw:
                try:
                    name = json.loads(raw).get("displayName")
                except json.JSONDecodeError:
                    name = None
                break
        types = Counter()
        for status, path, _old in files:
            if f"/pages/{guid}/" in path and path.endswith("/visual.json"):
                raw = git.show(git.base if status[0] == "D" else git.head, path)
                if raw:
                    try:
                        vt = (json.loads(raw).get("visual") or {}).get("visualType")
                    except json.JSONDecodeError:
                        vt = None
                    if vt:
                        types[vt] += 1
        resolved[name or f"(unknown page {guid[:8]})"] = {
            "page_status": sorted(page["status"]),
            "visuals": dict(page["visuals"]),
            "visual_types": dict(types.most_common(8)),
        }

    ev = {
        "pages": resolved,
        "other_files": other[:40],
        "theme_changed": any("StaticResources" in p or "theme" in p.lower() for _, p, _ in files),
        "report_json_changed": any(p.endswith("/report.json") for _, p, _ in files),
        "bookmarks_changed": any("/bookmarks/" in p for _, p, _ in files),
    }
    pbirs = [p for _, p, _ in files if p.endswith(".pbir")]
    ev["pbir_files_changed"] = [Path(p).name for p in pbirs]
    if pbirs:
        ev["pbir_diff"] = [
            line.strip()[:220] for line in git.diff(*pbirs).splitlines()
            if line.startswith(("+", "-")) and not line.startswith(("+++", "---"))
        ][:40]
    return ev


def generic_evidence(git: Git, paths: list[str], files) -> dict:
    stat = git.run("diff", "--stat", git.range, "--", *paths) if paths else ""
    return {
        "files_sample": [f"{s} {p}" for s, p, _ in files[:40]],
        "diffstat": stat.strip().splitlines()[-1:],
    }


# ------------------------------------------------------------------------ main

def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--repo", default=None, type=Path,
                    help="repo path (default: the git repo containing the working directory)")
    ap.add_argument("--base", required=True, help="target ref of the release PR, e.g. origin/main")
    ap.add_argument("--head", required=True, help="source ref of the release PR")
    ap.add_argument(
        "--tasks", type=Path,
        help="existing child tasks JSON; omit to discover task candidates",
    )
    ap.add_argument("--out", type=Path, help="evidence JSON output path")
    ap.add_argument("--pathspec", default=None,
                    help="limit folder discovery, e.g. 'solution' (default: whole diff)")
    ap.add_argument("--mapping-only", action="store_true",
                    help="print the task -> folder mapping and exit without extracting evidence")
    ap.add_argument("--config", action="store_true",
                    help="load folder conventions from the repo's release-notes config")
    args = ap.parse_args()
    configure_stdio()

    repo = repo_root(args.repo)
    conv = Conventions(effective_config(repo) if args.config else None)
    git = Git(repo, args.base, args.head, conv)
    all_changed = git.changed(args.pathspec)
    assets = assign_assets(git, conv, all_changed)
    asset_paths = {p for asset in assets.values() for _, p, _ in asset["files"]}
    folders = {
        k for _, p, _ in all_changed if p not in asset_paths and (k := conv.group_key(p))
    }
    item_folders = {f for f in folders if f.endswith(conv.item_suffixes)}
    asset_titles = {key: asset["title"] for key, asset in assets.items()}

    if args.tasks:
        tasks = load_tasks(args.tasks, conv.child_types)
        try:
            titles = {**conv.task_titles(item_folders), **asset_titles}
        except SystemExit:
            titles = asset_titles
        # Assets match by exact title only; their leaf names repeat across solutions.
        mapping, problems = map_tasks(tasks, item_folders or folders, conv, titles)
        claimed = set(mapping.values())
        unclaimed = sorted((folders | set(assets)) - claimed)
    else:
        titles = {**conv.task_titles(item_folders), **asset_titles}
        keys = sorted(item_folders) + sorted(assets)
        tasks = [
            {
                "id": key,
                "task_key": key,
                "title": titles[key],
                "has_description": False,
                "state": None,
                "url": None,
            }
            for key in keys
        ]
        mapping = {key: key for key in keys}
        problems = []
        unclaimed = sorted(folders - item_folders)

    print(f"tasks: {len(tasks)}  mapped: {len(mapping)}  changed folders: {len(folders)}"
          f"  assets: {len(assets)}")
    for tid, folder in sorted(mapping.items(), key=lambda kv: str(kv[0])):
        title = next(t["title"] for t in tasks if t["id"] == tid)
        print(f"  {tid}  {title}  ->  {folder}")
    if unclaimed:
        print("\nfolders with no task:")
        for folder in unclaimed:
            print(f"  {folder}")
    if problems:
        print("\nMAPPING ERRORS:")
        for p in problems:
            print(f"  {p}")

    if args.mapping_only:
        sys.exit(2 if problems else 0)
    if problems:
        print("\nAborted: fix the mapping (or the task titles) before extracting evidence.")
        sys.exit(2)

    evidence = {}
    for task in tasks:
        folder = mapping[task["id"]]
        if folder in assets:
            files = assets[folder]["files"]
            paths = sorted({x for _, p, o in files for x in (p, o) if x})
        else:
            in_folder = git.changed(folder)
            files = [f for f in in_folder if f[1] not in asset_paths]
            # A folder that lost files to asset tasks reports only what is left.
            paths = (
                [folder] if len(files) == len(in_folder)
                else sorted({x for _, p, o in files for x in (p, o) if x})
            )
        ev = {
            **task,
            "folder": folder,
            "asset": folder in assets,
            "paths": paths,
            "file_count": len(files),
            "status_counts": dict(Counter(s[0] for s, _, _ in files)),
            "commits": git.commits(*paths) if paths else [],
            "contributions": git.contributions(*paths) if paths else [],
            "files": [{"status": s, "path": p, "old": o} for s, p, o in files][:400],
        }
        if folder.endswith(".SemanticModel"):
            ev.update(model_evidence(git, folder, files))
        elif folder.endswith(".Report"):
            ev.update(report_evidence(git, folder, files))
        else:
            ev.update(generic_evidence(git, paths, files))
        evidence[task["id"]] = ev

    payload = {
        "base": args.base,
        "head": args.head,
        "unclaimed_folders": unclaimed,
        "tasks": evidence,
    }
    out = args.out or Path("evidence.json")
    write_json(out, payload, indent=1)
    print(f"\nevidence written to {out} ({len(evidence)} tasks)")


if __name__ == "__main__":
    main()
