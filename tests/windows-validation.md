# Windows validation

Use PowerShell 7 on an unlocked Windows x64 test desktop. Set
`$env:SLIDEHAND_MAIN_ARCHIVE` to the absolute path of the original 0.4.3
Windows x64 ZIP. Build the add-on before testing. Run the desktop tests
one at a time. They open real windows and the soak test invokes real buttons.

```powershell
.\build-native.ps1 -MainArchive $env:SLIDEHAND_MAIN_ARCHIVE
.\tests\uia-lab.ps1
.\tests\ocr-report.ps1 -Baseline $env:SLIDEHAND_MAIN_ARCHIVE
.\tests\ocr-report.ps1 -Baseline $env:SLIDEHAND_MAIN_ARCHIVE -Small
.\tests\soak.ps1 -Count 300
.\tests\web.ps1 -Engine Code -ReadOnly
.\tests\web.ps1 -Engine Edge -ReadOnly
.\tests\web.ps1 -Engine Edge
```

## Measurements

On the 107-node Windows Forms fixture, median batched report time was
179.41 ms after skipping child lookups on direct native push buttons.
The previous batched run measured 230.28 ms. The unbatched control in
the final run measured 272.10 ms. Ten paired reports were equal.
The optimization relies on plain buttons having no virtual children.
Complex providers and unbatched action lookups still use the tree walker.

WinRT exact text and center matches against the original 0.4.3 build:

| Fixture | 0.4.3 | Lab |
| --- | ---: | ---: |
| Original 48 labels | 32 | 34 |
| Small labels, low contrast | 12/32 | 17/32 |
| Small labels, high contrast | 7/16 | 7/16 |

The small suite uses 9, 11, 12 and 14 pixel fonts. These synthetic
samples informed tuning and are not a held-out accuracy estimate.

The soak fixture alternates button names and checks every sequence number
against a log written by the window. A full snapshot is requested every
20 actions. Private bytes and handle counts cover the MCP process only.

Edge and VS Code use separate test profiles. WEB_SPARSE denotes a tree
with four or fewer nodes. In that case the test requires text evidence
from the actual page or editor. A successful OCR fallback does not count
as successful UIA invocation. The Edge action test additionally requires
the page to change after clicking the original label.

## Observed results

The final 300-action run took 301.924 seconds. The log contained exactly
1 through 300, in order. MCP private bytes went from 12,767,232 to
12,730,368 and handles from 260 to 261. The session directory was removed.
This is a five-minute sample and does not establish multi-hour stability.

Edge and VS Code both returned Window, Pane and Control only, even at
depth 60. Targeted OCR found LabOpen in both. Edge first-launch activation
was intermittent. Reusing the test profile with `-ReuseFixture` allowed
OCR lookup, but the real click returned input_blocked in both direct and
`-Managed` modes. Neither native web invocation nor the delayed page
update passed. No browser security setting was changed.
