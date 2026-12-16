# Architecture

Project-Mindflayer has three layers:

1. A portable installed baseline with universal workflow and safety rules plus task routing.
2. A thin repository `AGENTS.md` with verified engagement-specific configuration and a standalone safety floor.
3. Twelve reusable skills containing operational workflows and nested resources.

`AGENTS.md` is the substantive repository contract. Claude and Gemini import it through one-line native files; Codex, Cursor, and Copilot read it directly. Runtime discovery directories contain real scoped extensions, never compatibility shims or instructional scaffolding.

## Runtime architecture

Linux and macOS use the Bash 3.2-compatible installer and lifecycle tools.
Windows 10/11 uses PowerShell 7.4+-compatible counterparts, with PowerShell 7.4
LTS as the baseline, and does not require a Unix compatibility layer. Native
Windows behavior is CI-tested on GitHub's Windows runner. Git Bash is unsupported
and WSL2 remains best effort. Installed artifacts are platform-scoped: Bash
installer and lifecycle scripts target Linux/macOS, while PowerShell counterparts
target Windows. Release-draft tooling installs one portable Python 3.12+
generator on every platform: it opens the draft in Outlook on macOS and writes
an `.eml` file elsewhere or when Outlook is absent. Both
runtimes consume the same manifest, templates, technology catalog, policies, and
ownership model and must render project artifacts deterministically. Global
Windows skill discovery uses verified NTFS directory junctions; project skill
trees remain real files. Supported platforms and capability-specific dependencies
are defined in [system requirements](system-requirements.md).

## Project classification

New project installations model repository types and technologies as independent ordered sets. Repository types describe responsibilities and never grant permissions. Technologies are canonical identifiers from `config/technology-catalog.tsv`; ecosystem components use namespaced identifiers and contribute only their own policy.

Claude project settings are composed deterministically from the line-oriented technology policy. Exact duplicates are removed, identical denies suppress allows, and overlapping deny patterns remain. The installer performs composition with Bash 3.2-compatible shell and `awk` without adding a JSON-tool dependency.

The legacy single-profile path remains isolated: it uses the original template and static settings files. Join mode recognizes both schemas and never rewrites existing project guidance, except for the single `skills` metadata line when the skill selection is explicitly changed.

## Project skill selection

The project skill selection is declared in the committed `AGENTS.md` as `- **skills:** a, b` (or `none`), in manifest order, inside the repository identity section. An absent line means every skill, which keeps projects from earlier releases unchanged and keeps a default install byte-identical to the template. The ownership ledger is local and gitignored, so it records what one checkout installed and never decides what a project wants.

Selection is resolved before the first write: `--skills`, the interactive list (only with a terminal, never with `CI` or `MINDFLAYER_NONINTERACTIVE`), or the stored line. Removing a skill from the selection uses the verified-ownership removal path, so edited files are kept. A stored line that names an unknown skill or has no value is invalid: it is kept as written, nothing is removed as deselected, and the run reports it for migration, because a typo must never uninstall the skill it meant. The installer records each project skill root as a `directory` ownership record with evidence `skill-root`, placed first so that reverse-order uninstall considers it last; the lifecycle tools find roots through these records even when no skill is installed, and uninstall removes a root only when it is empty without preserving the record otherwise. A skill directory replaced by a link or a file is a local change: nothing is written or removed below it, and `--force` moves it aside as a whole. `sync-skills --add` extends the selection; without names it offers the unselected skills interactively. Skills a newer release introduces are reported as available and never added implicitly.

The selection, state, rendering, and migration-summary logic lives once per runtime in `tools/skill-state.sh` and `tools/skill-state.ps1`, which both the installer and the lifecycle tools load.

Each managed skill file is classified by comparing it with the release and with its recorded fingerprint: unchanged since installation but different from the release is a release update, applied with a diff; a fingerprint mismatch is a local change, shown as a diff and kept unless `--force` authorizes a backed-up replacement. Kept local changes are summarized under **Migration required** and make the run exit with status 2.

## Distribution contract

`manifest.tsv` has six tab-separated fields:

| Field | Meaning |
|---|---|
| `path` | Repository-relative source path |
| `type` | Artifact class such as baseline, template, skill, resource, setting, or script |
| `version` | Artifact lifecycle version |
| `consumers` | Comma-separated installation scopes or capabilities; `bundle` marks an artifact that ships in release archives but is never installed |
| `ownership` | Uninstall ownership class |
| `platforms` | Explicit comma-separated subset of `linux`, `macos`, and `windows` |

Global shared artifacts install under `~/.ai-toolkit/`. Skill rows use the `global,project:skills` capability instead of repeating tool names. A single tool-and-scope mapping resolves discovery roots for every selected skill-aware consumer.

Global skills remain canonical in `~/.ai-toolkit/skills/` and are linked into each selected discovery root. Project installs copy complete skill directories as real files: Codex uses `.agents/skills/`, while Claude and Copilot use `.claude/skills/`. The installer reads each bundled artifact once and deduplicates shared roots.

Public installation streams a release-hosted bootstrap entry point and requires
explicit mode and tool flags. The wrapper selects the platform, downloads the
versioned archive into temporary staging, and verifies its checksum and Cosign
keyless signature against the repository release workflow identity. Release
packaging projects one canonical manifest into platform-specific archives; no
second source inventory is maintained. Installers read the locally verified
archive and install only rows matching the target platform. The hidden local
flag remains an internal compatibility test path.

A successful global install writes the toolkit release stamp last. Obsolete project artifacts are removed during upgrade only when recorded ownership proof still matches. Modified or unowned files are preserved.

## Ownership lifecycle

Existing paths are preserved by default. A managed file that still matches its recorded fingerprint is updated in place, without a backup; an edited or unowned file is kept. Explicit `--force` replacement first creates a timestamped backup. Installation records each managed path and its content fingerprint or symlink target.

Drift synchronization derives project roots from the ownership ledger, limits itself to the selected skills, and rejects unsafe unmanaged paths. Uninstall removes only artifacts whose recorded ownership proof still matches and prunes empty managed parent directories.

The distribution repository is deliberately exempt from project installation because generated client `.claude/` and `.agents/` layouts would mix distribution sources with installed artifacts.

## Version domains

- `VERSION` in `bootstrap.sh` and `install.sh`: toolkit release version.
- Headers in `templates/AGENTS*.md`: repository-template schema versions.
- Skill and skill-resource rows in `manifest.tsv`: skill lifecycle versions.
