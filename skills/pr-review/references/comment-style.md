# Comment style

Write comments the way a senior reviewer on the team writes them: short,
direct, specific to the line. Most comments are one sentence.

## Language

Write every comment, including the general one, in the language the user
chose at the start of the run. Keep identifiers, keywords, and paths in
backticks and untranslated.

## Shapes

Pick the shortest shape that carries the finding.

| Shape | Use when | Example |
|---|---|---|
| Imperative | The fix is obvious | `Delete this.` · `Store this as a secret in Key Vault.` · `Delete this line; the metadata already handles it.` |
| Pointed question | The intent may be legitimate, or the reviewer lacks context | `Why DISTINCT here?` · `Is this needed?` · `Shouldn't this be \`true\` so we get an unknown row?` · `Why is this file included?` |
| Request | A convention or tidy-up the author should apply | `Move this to the top, as in \`<existing_model>\`.` · `Rename this to \`<name>_key\` to match the dimension.` |
| Consequence, then fix | The defect is not obvious from the line | `If <dependency> is down, <stage> fails and <downstream> never deploys. Move <step> to its own stage after <stage>.` |
| Suggested code | A concrete replacement is clearer than prose | `Try something like` followed by a fenced code block |

## Rules

- Anchor every convention point to the existing pattern by name: `as in
  \`<file or model>\``, `like we do in \`<command>\``, `<file> uses <pattern>;
  follow it.`
- Give the reason in a clause after the instruction (`..., since <reason>`),
  not a paragraph before it.
- Quantify cost when it matters: row counts, timeouts, environments affected.
- Ask whether a test covers guards, deletions, and destructive paths.
- State dependencies between comments: `Not needed if <other change> lands.`
- A repeated finding gets the full comment once; later occurrences say `See
  comment on \`<file>\`.` When the fix is one line, repeat the same short
  comment on each occurrence instead.
- A long finding gets a bold one-line title, the explanation, then numbered
  proposals.
- Use `Let's …` for a team-wide pattern, the imperative for a local fix.
- No greetings, praise, thanks, or filler in inline comments. Never sarcastic
  or about the author.
- A general PR comment, when the user wants one, addresses the author with an
  @mention and covers only what no single line can: scope creep, missing
  layers, rework of the whole change.
