# Batch execution

For known, reversible UIA button sequences in one foreground window, send one batch. Verify each transition locally. For example:

```json
{"steps":[
  ["invoke-button","--window","123","--text","Open","--expect-ready","Next"],
  ["invoke-button","--window","123","--text","Next","--expect-ready","Finish"],
  ["invoke-button","--window","123","--text","Finish","--expect-name","Done"]
]}
```

Use exactly one expectation per invocation. `--expect-ready` requires another uniquely named button to become visible and enabled after the action. An already ready button fails before input. The next step, if any, must invoke that button in the same window. Conditional links are rejected. `--expect-name` checks a new name on the original button. The wait budget is 0 to 5000 ms, default 1500. Check `batch.verified` for confirmed step numbers. A failed step may already have changed the app. Never replay `outcome_unknown`. On cancellation stop all work.

Use one `acu_batch` for a known sequence, including a single input step. The outer object uses `steps`. Each step is a CLI argument array of strings, including the window ID and coordinates. In contrast, the top-level `acu_snapshot.window` field is a number.

Replace 123 and the sample labels with the observed target. For an authorized, reversible navigation action send the following arguments to `acu_batch`.

```json
{"steps":[
  ["click-label","--window","123","--text","Show details"],
  ["expect-text","--window","123","--text","Hide details","--wait-ms","1500"],
  ["snapshot","--window","123","--fast","--llm"]
]}
```

For CLI use `batch --file steps.json` with just the array inside `steps`, or `batch --steps` with that array as one JSON string argument. Use the CLI for launch, file input, screenshot export and configuration. MCP batches reject file options.

- Use 1 to 24 steps within 60 seconds plus enforced input delays. Keep each MCP request or CLI batch document within 1 MiB.
- [Same-field typing](./keyboard.skill.md), Enter in the same editor and verified next-button links skip fixed gaps. For navigation use `key --window 123 --key enter --expect-ready "Show details"` (default 5000 ms) and optionally invoke that button next. Otherwise wait for destination-specific text and reobserve. Unverified inputs use a 1 second fallback. To force a delay add `"--action-gap-ms","3000"` to the next input (1000 to 5000 ms).
- Steps can observe, check text, send input or use controls. New observations replace prior IDs. Use a fresh ID for the first action. Start another batch when later steps depend on reading a new layout.
- To make one step optional, add `"--if-text","Details","--if-wait-ms","500"` to that step with an explicit window. Wait is 0 to 5000 ms, default 0. A miss skips just that step. Never condition a key release. Use `expect-text` when all later steps depend on a label.
- Read `batch.completed`, `batch.skipped` and `batch.final`. Only the last step returns its result. End with an explicit snapshot when you need `batch.final.state`. Reserve `--refresh-llm` and `--refresh-fast` for supported standalone input commands.
- On failure inspect the 1-based `batch.step`, `batch.command` and `release_failed` when present. Earlier actions may have succeeded. The plugin tries to release keys newly held by the failed batch. [Observe before retrying](./recovery.skill.md).
