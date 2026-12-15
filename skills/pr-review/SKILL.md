---
name: pr-review
description: Review a GitHub or Azure DevOps pull request against the repository's own conventions and structure, scoped strictly to the branch's changes, optionally applying other installed review skills, and post blunt, precise inline comments after preview and approval. Use when asked to review, audit, or comment on a PR.
---

# PR Review

Read [provider behavior](references/providers.md) before the first provider command and [comment style](references/comment-style.md) before drafting comments.

1. Ask which language to write the comments in. Always ask, every run; never infer it from the PR or a previous run.
2. Take the PR number or URL. Detect GitHub or Azure DevOps from the URL or the `origin` remote. Check auth; if it fails, stop and name the command to run. Never pick an org, project, or account yourself.
3. Resolve the target and source branches and the head commit SHA. Fetch both, compute the merge base, and review only `git diff <merge-base>...<head>`. Ignore everything the branch did not change.
4. Ask which extra skills to apply. List the review-capable skills actually available in this session (for example `ponytail-review`, `engineering-auditor`, `security-review`, and domain skills such as `kimball-model` or `terraform-scaffold` when the diff touches their domain). Multi-select, default none. Run each chosen skill restricted to the PR diff and merge its findings into one comment list. Never invoke a skill the user did not choose.
5. Learn the repository's conventions before judging: read `AGENTS.md`, `CLAUDE.md`, contributing guides, lint, format, and test configuration, and for every changed file the neighbouring files of the same kind (naming, layout, error handling, test placement, registry or manifest entries). Never read prohibited secret files or values.
6. Review the diff for correctness, fit with those conventions and the repository structure, missing companion changes the repository requires (tests, manifest or registry entries, docs, version bumps), and security. Read connected code when needed, but only comment on lines inside the diff hunks. A problem outside the diff that the change causes anchors on the changed line that causes it.
7. A convention or structure finding must name the existing pattern it breaks in the comment (`as in <file>`); keep its `path:line` in the preview. No findings from personal taste, and no findings on code the PR did not touch.
8. Write every comment as an inline comment, one issue each, following [comment style](references/comment-style.md): short, blunt, and precise, in the chosen language. No greetings, praise, or filler; never insulting, sarcastic, or about the author.
9. Ask whether a general PR comment is wanted; default no. Draft one only on yes: @mention the author and keep it to what inline comments cannot carry.
10. Preview every comment as a table (file, line, side, text), plus the general comment if any. Ask for approval; apply any edits or removals the user makes.
11. Before posting, re-read the PR head SHA. If it moved, stop and re-review the new diff. Post exactly the approved comments: one review on GitHub, one thread per comment on Azure DevOps. Report what was posted and its links.

Stay read-only until step 11. Never approve, request changes, vote, resolve threads, edit code, or push unless separately asked. If there are no material findings, say so and post nothing.
