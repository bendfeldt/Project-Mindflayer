# Providers — GitHub and Azure DevOps

Commands use Bash line continuation. On native Windows, run the same CLI
arguments from PowerShell with backtick continuation.

Comment text never goes on the command line: write the request body to a JSON
file and pass the file. This keeps quotes, newlines, and non-ASCII intact on
every shell, including the Windows `az.cmd` shim.

## Auth

| Provider | Check | Fix |
|---|---|---|
| GitHub | `gh auth status` | `gh auth login` |
| Azure DevOps | `az account show` | `az login` |

Never guess an account, org, or project. If the check fails, stop and tell the
user which command to run.

## Line anchoring

Comment only on lines inside the diff hunks.

| Line in the diff | GitHub `side` | Azure DevOps context |
|---|---|---|
| Added (`+`) or unchanged context | `RIGHT` | `rightFileStart` / `rightFileEnd` |
| Deleted (`-`) | `LEFT` | `leftFileStart` / `leftFileEnd` |

Line numbers are file line numbers on that side, not diff positions.

## GitHub

```bash
gh pr view <PR> --repo <owner>/<repo> \
    --json number,url,baseRefName,headRefName,headRefOid
git fetch origin "+<baseRefName>:refs/pr-review/base" "+pull/<PR>/head:refs/pr-review/head"
git diff "$(git merge-base refs/pr-review/base refs/pr-review/head)" refs/pr-review/head
```

`pull/<PR>/head` also works for PRs from forks. The `+` replaces refs left from an
earlier review. Delete `refs/pr-review/*` when the review is done.

Post all approved comments as one review. `review.json`:

```json
{
  "commit_id": "<headRefOid>",
  "event": "COMMENT",
  "body": "<general comment, or omit the key>",
  "comments": [
    {"path": "src/app.py", "line": 42, "side": "RIGHT", "body": "<comment>"},
    {"path": "src/app.py", "start_line": 50, "start_side": "RIGHT", "line": 54, "side": "RIGHT", "body": "<multi-line comment>"}
  ]
}
```

```bash
gh api --method POST repos/<owner>/<repo>/pulls/<PR>/reviews --input review.json
```

Use `event: COMMENT` only. Never `APPROVE` or `REQUEST_CHANGES` unless the user
asked for it separately. A 422 naming a line means it is outside the diff:
re-anchor or drop that comment, never post it as a general comment instead.

## Azure DevOps

```bash
az repos pr show --id <PR> --org https://dev.azure.com/<org> -o json
# -> repository.id, repository.project.name, sourceRefName, targetRefName,
#    lastMergeSourceCommit.commitId (the head SHA for drift checks)
git fetch origin "+<targetRefName>:refs/pr-review/base" "+<sourceRefName>:refs/pr-review/head"
git diff "$(git merge-base refs/pr-review/base refs/pr-review/head)" refs/pr-review/head
```

Delete `refs/pr-review/*` when the review is done.

Base URL for the REST calls below:
`https://dev.azure.com/<org>/<project>/_apis/git/repositories/<repo-id>/pullRequests/<PR>`.
`az rest --resource 499b84ac-1321-427f-aa17-267ca6975798` handles the token
exchange; there is no PAT to manage.

```bash
az rest --method get --resource 499b84ac-1321-427f-aa17-267ca6975798 \
    --uri "<base>/iterations?api-version=7.1"
# -> highest id is the latest iteration
```

One thread per inline comment. `thread.json`:

```json
{
  "comments": [{"parentCommentId": 0, "content": "<comment>", "commentType": 1}],
  "status": "active",
  "threadContext": {
    "filePath": "/src/app.py",
    "rightFileStart": {"line": 42, "offset": 1},
    "rightFileEnd": {"line": 42, "offset": 1}
  },
  "pullRequestThreadContext": {
    "iterationContext": {"firstComparingIteration": 1, "secondComparingIteration": <latest>}
  }
}
```

```bash
az rest --method post --resource 499b84ac-1321-427f-aa17-267ca6975798 \
    --uri "<base>/threads?api-version=7.1" \
    --headers Content-Type=application/json --body @thread.json
```

`filePath` starts with `/`. A general comment is the same request without
`threadContext` and `pullRequestThreadContext`. Never vote, complete, or
resolve threads unless the user asked for it separately.
