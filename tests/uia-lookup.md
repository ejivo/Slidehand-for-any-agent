# Windows UIA lookup benchmark

Run `tests/uia-lab.ps1` and then `tests/phase-two.ps1` on an interactive desktop.
The first fixture has 100 labeled Windows Forms buttons and 107 UIA nodes.
Each of 20 timed lookups checks a different button and a missing second name.

| Operation | Median (ms) | P95 (ms) |
| --- | ---: | ---: |
| Original lookup | 226.89 | 232.09 |
| Warm lookup | 7.84 | 8.85 |
| Recheck across 100 targets | 0.39 | 0.59 |
| Full walk after changes | 223.61 | 235.62 |

Warm lookup enumerates native children and reads live button labels. It still
scales with button count. Cold lookup and unsupported layouts can require a
full walk. The fast path targets simple Windows Forms and #32770 windows.
Only the Windows Forms fixture was measured. Browser and model latency are
outside this benchmark.

The fixture checks removal, recreation, duplicate names, stale observations
and cold cache rebuilding. All seven phase-two cases passed. The three-button
chain took 405 ms. Click to text took 52 ms, text to Enter took 44 ms, and
Enter to the next action took 1385 ms with simulated loading.

## Full regression after bounded traversal

The walker now retains one pending sibling per level. The nested panel fixture
checks duplicate rejection and compares paths and runtime IDs against full
traversal for limits 1, 3 and 12. Warm lookup measured 7.63 ms median and
8.48 ms P95. The full walk measured 233.43 ms median and 240.40 ms P95.
No full-walk speedup was observed.

With local deepseek-r1:8b on 20 paired synthetic tasks, release 0.4.3 completed
19 (one element_not_found) and the lab completed 20. Neither misclicked.
Median times were 1576.5 and 1017 ms, with 40 and 20 model calls and 1760
and 660 input tokens respectively. These compare whole workflows.

The schema-aware OCR benchmark scored 32/48 at 20 ms median for both builds.
Blind tasks scored 10/12 from reports and 12/12 with two image checks.
Both direct and managed smoke suites passed including focus, input, MCP and
Esc. Overlay capture flags passed. GPU dependencies were hash checked only.

## Batched UIA properties

Ten alternating pairs on the same static fixture returned equal full reports.
Median report construction took 253.57 ms with live reads and 226.82 ms
with batched properties. Password status and action checks remain live.
This comparison excludes OCR, model calls and application startup.
The warm label lookup median was 7.76 ms. A null navigation result with
S_OK is normal at the end of a branch and must not trigger a second query.
