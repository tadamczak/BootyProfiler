# Changelog

## 1.1.0-dev.13 — 2026-12-11

- Withdraw native menu interception after recurring client menu errors. Profile Booty leaves menu functions untouched and explicitly reports this coverage as unavailable; saved reports remain readable.

## 1.1.0-dev.12 — 2026-12-11

- Preserve nil argument slots and trailing return values in shared menu timing, including Luna's explicit dropdown frame and cursor anchor.

## 1.1.0-dev.11 — 2026-12-11

- Trace shared native dropdown phases during Profile Booty; retain the longest calls in Export and identify slow boundaries in Health Check. Stop restores owned hooks.

## 1.1.0-dev.10 — 2026-12-11

- Preserve all selected Profile Booty operation rows (up to 512) when memory measurement is enabled.

## 1.1.0-dev.9 — 2026-12-10

- Attribute fixed-signature Booty operation heap growth without per-call packing; show unmeasured coverage and retain separate CPU and memory export rankings.
- Health Check identifies the largest measured Booty heap-growth operation; grouped results retain unmeasured coverage.

## 1.1.0-dev.8 — 2026-12-06

- Apply the profiler background fill through BootyLib.

## 1.1.0-dev.7 — 2026-12-05

- Update shared UI integration. Requires BootyLib 0.2.0-dev.2 or later.

## 1.1.0-dev.6 — 2026-11-05

- Keep BootyActionBars native hiding intact during All Addons capture; update BootyActionBars to 0.1.0-dev.56 together with this fix.
- Exclude native visibility guards from interception while continuing to measure addon event handlers.

## 1.1.0-dev.5 — 2026-10-24

- Remove the obsolete MuklaClassicSkin loading reference.

## 1.1.0-dev.4 — 2026-10-22

- Show database size summaries per addon, with expandable collection details and matching comparisons.

## 1.1.0-dev.3 — 2026-10-22

- Add on-demand estimated saved Lua sizes for whole databases and collections, with B/KB/MB comparison; old reports retain their counts without inventing byte totals.

## 1.1.0-dev.2 — 2026-10-22

- Keep addon selection, Start/Stop and database measurement controls visible in the scrollable Booty Diagnostics views.

## 1.1.0-dev.1 — 2026-10-22

- Add Booty Diagnostics with selected-addon timing, per-addon summaries and explicit operation coverage.
- Add on-demand Database Statistics with eight retained measurements and baseline comparisons; no RAM or disk scans.

## 1.0.0-dev.12 — 2026-10-09

- Use Booty labels in current profiles and keep previous recorded reports readable.

## 1.0.0-dev.11 — 2026-10-08

- Include all ten ordinary action bars in Profile Action Bars, up to121 explicit targets, while retaining capture restoration and partial-coverage checks.

## 1.0.0-dev.10 — 2026-10-07

- Keep cached slash commands and quick-menu actions paused until the product is explicitly resumed.

## 1.0.0-dev.9 — 2026-10-06

- Mark Profile Action Bars as partial when optional pet or form bars are configured outside its ordinary-button scope.

## 1.0.0-dev.8 — 2026-10-06

- Explain that toggling action-bar titles, key labels or counts also changes the recording setup.

## 1.0.0-dev.7 — 2026-10-06

- Explain that changing action-bar columns or spacing also changes the recording setup.

## 1.0.0-dev.6 — 2026-10-06

- Explain that moving or scaling any action bar changes the recording setup; finish layout editing before a comparison.

## 1.0.0-dev.5 — 2026-10-06

- Include initialized custom action bars in Profile Action Bars, keeping disabled bars' zero counters in exports.
- Record custom-bar state and mark configuration or target changes during a recording as partial coverage.

## 1.0.0-dev.4 — 2026-10-06

- Add Profile Action Bars to measure its event handler and native cooldown callbacks with all scoped counters retained in exports.
- Record initial/final bar state and capture limits; install measurement hooks only during recording and restore them at Stop.

## 1.0.0-dev.3 — 2026-10-05

- Keep the standalone Profiler, Settings and Live Monitor in the shared window order.

## 1.0.0-dev.2 — 2026-10-05

- Organize standalone Settings under Profile and Profiler using the shared library.
- Use the distinct Profiler navigation icon when integrated into Suite.

## 1.0.0-dev.1 — 2026-10-05

- Development prerelease for the independent Booty product distribution; BootyLib is required.

- Add a standalone Profiler window, minimap menu and settings with optional Booty Suite integration.
- Share the BootyLib interface while preserving callback, early-login, health and export behavior.
- Keep Profile All independent of the selected Booty diagnostic scope and protect reload during active product work.
- Preserve Live Monitor geometry when loading legacy settings profiles; resets retain recording exports and login reports.
