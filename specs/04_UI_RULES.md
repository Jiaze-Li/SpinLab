# UI Visual & Interaction Rules

Status: active

Scope: global visual and interaction standards for the whole app (typography, text colour, control roles/sizing/alignment, spacing scale, button styles, disclosure, information rules, shell, hover, accessibility). Surface-specific specs inherit these rules and must not redefine them; the Workbench controls surface (organisation, layout, responsive behaviour) is owned by `specs/06_WORKBENCH_CONTROLS_UI.md`.

Concrete values for any rule live only in the token files named below (and the Shared Components table), never in a surface spec.

---

## Core Design Philosophy

- **Scientific-task centred, high effective information density.** SpinLab UI serves research workflows first. Reuse known context across views and remove duplicate decisions before adding controls. Reading a saved figure must not start a new analysis. Show its sources and make recomputation an explicit action. Across the workflow, keep critical content readable, actions reachable, and visual hierarchy clear while delivering high effective information density.
- **Native macOS baseline, content-adaptive layout.** Prefer native macOS interactions and existing design tokens (`AppFontScale`, `AppSpacing`, `FlowLayout`, `MetadataViews`). Layouts must adapt to their content and the container's actual offered width rather than forcing content into rigid single-line widths. Unify design logic and visual language, not every screen's structure.
- **Proportional governance.** Minor visual differences that do not affect comprehension or operability are acceptable. Extract shared components or add automated checks only when a pattern or defect recurs and the maintenance/false-positive cost is clearly lower than the defect prevention value.

---

## Enforcement

- `scripts/check_ui_rules.sh` (CI: UI Rules Guard) rejects new numeric spacing literals, `.caption`/`.caption2`/`.footnote`/`.subheadline` fonts, new hardcoded CJK UI literals (`cjk-ui-literal`), and new non-standard disclosure headers (`disclosure-group`: direct `DisclosureGroup(...)` calls or manual `chevron.down`/`chevron.right` toggles instead of `CollapsibleSectionHeader`) in the UI directories listed in `UI_SCOPE` of `scripts/ui_rules_check.py` (plus `Sources/SpinLabApp/Library/Logic/LibraryResultService.swift`). Existing occurrences are recorded in a per-file baseline (`scripts/ui_rules_baseline.json`) that may only shrink.
- Not yet machine-checked: semantic text contrast and sheet/narrow-pane geometry; these rely on layout tests, real-window checks, and review.

## Font Readability

- `[HARD][must]` All text intended for primary user reading (status messages, list items, labels, panel content) must use `.callout` or larger.
- `.caption` is acceptable only for supplementary metadata (timestamps, tolerances, icon badges).
- `.caption2` is reserved for non-essential decorative hints only.
- Do not use `.footnote` for content the user needs to read.

## Readable Text Color

- `[HARD][must]` Primary body copy, core scientific values, and primary interactive labels use `.primary` (or omit `foregroundStyle`, which defaults to primary). Never hide critical information behind low-contrast custom gray foregrounds.
- Field name labels in key-value rows (such as `MetadataValueRow`), supplementary helper/status notes, timestamps, and count badges may use the system `.secondary` foreground when they remain clearly legible against the standard macOS background.
- Semantic states — error, warning, success, selected — may use the existing semantic colors (red / orange / green / accent).

## Font Family Consistency

- `[HARD][must]` Normal interface copy, labels, and scientific parameter names use the app/system font family consistently.
- Machine identifiers (such as `smp_…` Sample UIDs), file-system paths, version strings, hashes/rule fingerprints, and aligned tabular numeric read-outs may use `.monospaced()` where character-level distinction aids reading.

## Control Visual Contract

VC-4 (minimum usable size), VC-5 (baseline alignment), VC-6 (spacing relations), and VC-7 (operability before density: wrap or stack instead of clipping) apply across the app. The strict token-entry and role rules (**VC-1**, **VC-2**, **VC-3**, and **VC-8…VC-11** requiring `WorkbenchUIStyle`, `WorkbenchControlMetrics`, and `WorkbenchInputWidth`) govern the **Workbench Controls Surface** (see `06_WORKBENCH_CONTROLS_UI.md`) and any surface that explicitly adopts the Workbench control primitives; ordinary Library/Inbox forms may use native SwiftUI controls and standard tokens directly.

- **VC-1 Text roles** `[HARD][must]` Control text has exactly three roles, all at the readable size above and in primary colour: *label* (semibold; names a control), *value* (regular; typed/selected/read-out value), *hint* (regular; helper or availability text). Hierarchy is weight and layout, never gray or a smaller size. A disabled control uses the system disabled style.
- **VC-2 One role per level** `[HARD][must]` Sibling labels use the label role whatever the native control is: checkbox titles, picker/field/slider/stepper labels. Native default `Toggle`/`Picker`/`Stepper` title styling is not allowed to differ; the shared control primitives apply the role. Numeric read-outs beside a control use the value role.
- **VC-3 No literal control text styles** `[HARD][must]` Control code takes fonts and text colours only from `WorkbenchUIStyle`; inline `.font(.system(size:))`, `.caption*`/`.footnote`/`.subheadline` and gray/`.secondary` foregrounds are forbidden (icon-only glyphs and the system placeholder style of an unset input are exempt). Readable hints wrap or are fully accessible; they are not truncated to one line.
- **VC-4 Minimum usable size** `[HARD][must]` Every interactive control keeps its own minimum, measured on the control itself (never its parent group): Slider ≥ slider minimum, text field ≥ compact field width, menu picker ≥ picker minimum, stepper (arrows + value) ≥ stepper minimum, icon-only button hit area ≥ hit-target minimum. A control that would fall below its minimum moves to a new line instead of shrinking. `.mini` control size is not used for interactive targets.
- **VC-5 Baseline alignment** `[HARD][must]` Controls sharing a visual line align on the first text baseline of their label/title; native control heights are not forced equal. A label column keeps one leading edge; labels are never centred.
- **VC-6 Spacing relations** `[HARD][must]` Spacing is chosen by relation, from `AppSpacing` via `WorkbenchControlMetrics`: label↔input (label gap), items within one row, rows within a group, lines of wrapped groups, group↔group. Spacing is never reduced to make something fit; wrapping is used instead. No extra nested `GroupBox`.
- **VC-7 Operability before density** `[HARD][must]` Compactness never outranks VC-1…VC-5: when width is short the order is wrap → stack label above input → grow height (scroll). Never shrink fonts or compress a control below VC-4. Logically paired controls stay whole (Min with Max; Gap label with its field).

- **VC-8 Content-fit sizing** `[HARD][must]` A menu selector takes the native control's own intrinsic width (`workbenchContentFitMenu`): the widest complete option as the control really renders it in its actual environment, including the system arrows and insets — no width is measured elsewhere or imposed from outside, and no comfort padding is added on top of the built-in room. It therefore cannot be narrower than its text needs, does not change when the selection changes, and never falls below the VC-4 menu minimum. A row that cannot hold it beside its label moves the label above it (whole-group wrap); the control is never squeezed, and width is never reduced by a smaller control size, smaller or grey text, ellipsis or clipping — full display always outranks a narrower control. Display text may be shortened only when the scientific meaning stays recognisable and the full name remains in the tooltip and the accessibility value; stored values and algorithms never change with display text.
- **VC-9 Repeated-row alignment** `[HARD][must]` Structurally identical rows (same ordered controls, differing only in a row label or in values) share semantic column edges: each column is as wide as its widest cell over all rows, so a short label or the current selection never shifts the controls after it, and a wrapped table breaks at the same column in every row. This applies only to such repeated rows — it is not a fixed column grid for the Workbench.
- **VC-10 Semantic proximity** `[HARD][must]` A main setting and the setting that only qualifies it stay adjacent and share a line while they fit; only when the width is short does the pair wrap, as a whole and after the main setting (VC-7).
- **VC-11 Non-redundant labelling** `[HARD][must]` One meaning is shown once per level. A range input may use one shared visible label, two fields and a range connector; the connector is decorative, and each field keeps its own accessibility label so the two bounds stay independently addressable. Repeating the shared label's words as visible captions in front of the fields is not allowed.

| Rule | Implementation | Check |
|---|---|---|
| VC-1/2 | `WorkbenchUIStyle` roles; `WorkbenchCheckbox` shared primitive (`Controls/Common`) | `ControlsSurfaceLayoutTests` role probe; AST rule `controls-literal-text-style` |
| VC-3 | same tokens; `scripts/controls_contract_ast.py` | `scripts/test_controls_contract.sh` negative fixture |
| VC-4 | size tokens in `WorkbenchInputWidth`; per-control probe in `WorkbenchControlLayout.swift` | `ControlsSurfaceLayoutTests` minimum-size problems |
| VC-5 | `WorkbenchFlowLayout` / `WorkbenchControlRow` baseline placement | `ControlsSurfaceLayoutTests` baseline problems |
| VC-6/7 | `WorkbenchControlMetrics`, `WorkbenchFlowPlanner` | `WorkbenchFlowPlannerTests`, `ControlsSurfaceLayoutTests` |
| VC-8 | `workbenchContentFitMenu`, `WorkbenchControlRow(atomic:)` | `ControlsRepeatedRowAndCompactMenuTests` |
| VC-9 | `WorkbenchAlignedRows` | `ControlsRepeatedRowAndCompactMenuTests` |
| VC-10 | nested `WorkbenchControlFlow` inside the group | `ControlsRepeatedRowAndCompactMenuTests` |
| VC-11 | `HeatmapZRangeAccessibility`, Manual Z range row | `ControlsRepeatedRowAndCompactMenuTests` |

## Font Scale

- `[HARD][must]` Structural heading fonts must use `AppFontScale` constants (defined in `Shared/UI/AppFontScale.swift`), never inline font literals.
- Three-level hierarchy:
  - `sectionTitle` = `.title2.bold()` — top-level area titles
  - `sectionHeader` = `.title3.weight(.semibold)` — collapsible section headers
  - `groupHeader` = `.headline` — GroupBox labels, subsection headers
- Adding a new heading level requires updating `AppFontScale` first, then using the new constant.
- Body/content fonts (.callout, .body, .caption) remain contextual and are not part of the heading scale.

## Spacing Scale

- `[HARD][must]` All new layout spacing must use `AppSpacing` constants (defined in `Shared/UI/AppSpacing.swift`), never bare numeric literals.
- Seven-level scale:
  - `xxs` = 2 — tight inline elements
  - `xs` = 4 — compact groups, small padding
  - `sm` = 6 — icon+text gaps, related items
  - `md` = 8 — standard stack spacing, standard padding
  - `lg` = 12 — section body spacing, GroupBox internals
  - `xl` = 16 — between major sections
  - `xxl` = 24 — outer margins, dialog padding
- Legacy values outside the scale (3, 10, 14, 20) should be migrated to the nearest scale value when surrounding code is next modified.

## Button Style Convention

- `[HARD][must]` Button styles follow a four-tier convention:
  - `.borderedProminent` — primary / commit actions (Analyze, Save, Apply, Confirm)
  - `.bordered` — secondary actions (Clear, Revert, Export, Done, navigation-style)
  - `.borderless` — inline actions within lists or compact panels (toggle, delete, field-level edit)
  - `.plain` — icon-only buttons with no visible chrome (chevron sort, close, minimal toggle)
- Default (no explicit style) is acceptable for secondary actions in macOS context (equivalent to `.bordered`).
- Destructive actions use `.bordered` with `.foregroundStyle(.red)`, not `.borderedProminent`.
  - Exception: the final confirmation button of a dialog for an irreversible action may use `.borderedProminent` with a red tint, because the cancel path is explicit and the dangerous choice must read as dangerous.
  - Every destructive button keeps `role: .destructive`. An irreversible confirmation button is not bound to `.defaultAction` (Return must not trigger it); Cancel is bound to `.cancelAction`.

## Disclosure Sections

- `[HARD][must]` All collapsible section headers must use `CollapsibleSectionHeader` component (defined in `Shared/UI/CollapsibleSectionHeader.swift`).
- Full-width hit area on header row, not just chevron (enforced by component's `.contentShape(Rectangle())`).
- Collapsed visual state must match persisted state.
- Do not create new manual chevron+HStack implementations.
- Scope: this covers section-level disclosures. Tree-node and list-row expansion (outline trees, browser rows) is not a section header and keeps its native or row-specific control. Expanded content is indented with `CollapsibleSectionHeader.contentIndent`; extra header content (counts, warning icons) goes in the header's trailing slot.

## Human-Readable Information

- `[HARD][must]` Normal workflow UI must not directly display parser raw keys, enum raw values, serialization syntax, canonical machine identifiers, internal storage keys, or debug-only field names. Internal canonical/raw values may continue to exist in the data model, audit records, and debug logs, but must not be rendered in normal workflow UI.
- Allowed: user-defined identifiers (e.g. Batch ID), human-readable sample identity, human-readable source note paths, Registry field names (column headers), human-readable values.

## Information Non-Redundancy

- `[HARD][must]` Within one inspector or confirmation surface, a fact already clearly shown in one section must not be repeated verbatim in another; every secondary/detail section must answer a new question rather than restating an answered one.
- `[HARD][must]` Sibling readable content within one inspection surface must share a consistent leading alignment/leading edge. Do not introduce unmotivated left-to-indented or centered-to-left jumps between sibling sections; indentation is only allowed when it expresses real parent/child hierarchy. Centered text is reserved for empty, loading, or standalone-status states — never normal metadata/detail content.

## Language and Date-Time Display

- `[HARD][must]` All user-facing text in the whole project is English: labels, buttons, hints, status and error messages, on the desktop app and on the web/phone pages alike. User data (names, notes, Rules Book entries, metadata the user typed) is shown as entered and is not translated.
- `[HARD][must]` A date-time shown for status or freshness ("synced", "updated", "exported") uses the short form `MM-DD HH:mm` (24-hour, viewer's local time, e.g. `11-15 14:32`) on every surface. A date-time from another year than the current one, and any record, file name or export, uses the full `YYYY-MM-DD HH:mm` / `YYYY-MM-DD` form instead.

## Sheets and Dialogs

- `[HARD][must]` New and changed form sheets use `AdaptiveSheet` (`Shared/UI/AdaptiveSheet.swift`), which implements the sizing and pinned-action rules below; do not hand-roll sheet height or scroll logic. Exceptions: native `alert` / `confirmationDialog`, and browser-style sheets whose content is a list or tree. A small fixed-content confirmation dialog may keep its own layout while it fits the screen. When the screen cannot fit even the title and actions, the action buttons win over the middle area.
- `[HARD][must]` A sheet or dialog sizes to its content: set a minimum width only; never a fixed height, and no visible scroll bar or scrollable overflow for a short form. Dialog padding uses `AppSpacing.xxl`; label columns align to the widest label (use `Grid`).
- `[HARD][must]` **Long forms.** "Sizes to its content" holds only while the content fits the screen. A form taller than the available screen height keeps its title bar and its action buttons (Cancel / confirm) pinned and always visible, and only the middle scrolls; the middle's height is its natural height capped to the screen's visible height minus the pinned bars and a margin. An action button must never be pushed off-screen or under the Dock.
- `[HARD][must]` **Information density on wide sheets.** A sheet wide enough for two label+control pairs puts two pairs on one line instead of one field per row; label and control columns keep identical edges across rows (VC-9). Wide, long single-field rows are used only for genuinely long input (notes, paths). Density never outranks VC-4/VC-7: when width is short the pairs wrap back to one per line.
- `[HARD][must]` **Same data, per-device layout.** A form that exists on more than one surface (for example the desktop sheet and the phone web page) shares one definition of its fields, units and required rules, but each surface lays them out for its own screen: desktop uses width (pairs per line, pinned actions); phone uses one scrolling column. Layout is never copied from one surface to the other.
- Verification: any change to a sheet or dialog is checked on a real screen (real-app GUI validation, Cua Driver first; a UTM VM only when explicitly authorized) with the window fully on screen and its action buttons visible before it is called done.

## App Shell Layout

- Use a stable three-column app shell as default (`WorkspaceLayoutDefaults.standard`: `leftMin = 180`, `centerMin = 420`, `rightMin = 320`, `WorkspaceDivider.thickness = 9`, total minimum window width **`938 pt`**, enforced by `SpinLabApp` main `WindowGroup` `.frame(minWidth: WorkspaceLayoutDefaults.standard.minimumTotalWindowWidth)`):
  - left: navigation (with room for future secondary menu)
  - center: workspace/actions (primary operations; in Sample Workspace, batch selector and Sample plots overview)
  - right: inspector/output (details, sample dossier: tags, results, measurement data, measurements done, metadata, previews; Library Overview)
- Keep critical workflow actions in the center workspace column; sample-level dossier inspection and lightweight current-result entry belong to the right inspector column.
- **Right-column narrow-width floor (`rightMin = 320 pt`, Sample Detail inner width `264 pt`):** Views mounted in the right inspector column must never place multiple fixed-`minWidth` controls in a single horizontal row whose combined minimum width exceeds the available inner width. When horizontal room is tight, use two-row groupings or `FlowLayout` wrapping so every interactive control and action button remains unclipped and reachable at 320 pt.
- Never use raw HSplitView with hardcoded frames — use `AppWorkspaceShell`.
- Workbench controls (Common / Plot / Workflow Specific) are governed by `specs/06_WORKBENCH_CONTROLS_UI.md`, which inherits this document; controls layout rules are not defined here.

## Hover Popover

- Must use `.hoverPopover()` modifier, never custom hover/dismiss implementations.
- Parameters standardized: showDelay 1s, dismissDelay 500ms.

## Accessibility

- `[HARD][must]` Icon-only buttons must have `.accessibilityLabel()` describing the action.
- Status indicators should not rely solely on color; pair with text or distinct icon shapes.

## Shared Components

| Component | Location | Purpose |
|---|---|---|
| `AppWorkspaceShell` | `Shared/UI/AppWorkspaceShell.swift` | Two-column workspace shell |
| `CollapsibleSectionHeader` | `Shared/UI/CollapsibleSectionHeader.swift` | Unified collapsible header |
| `AdaptiveSheet` | `Shared/UI/AdaptiveSheet.swift` | Sheet layout: pinned header and actions, middle sized to content and capped to the window's screen |
| `AppFontScale` | `Shared/UI/AppFontScale.swift` | Heading font constants |
| `AppSpacing` | `Shared/UI/AppSpacing.swift` | Spacing scale constants |
| `FlowLayout` | `Shared/UI/FlowLayout.swift` | Flow/wrap layout for tag chips |
| `MetadataViews` | `Shared/UI/MetadataViews.swift` | MetadataValueRow, EditableMetadataField, WrappingValueText |
| `HoverPopoverModifier` | `Shared/UI/HoverPopoverModifier.swift` | Standardized hover popover |
| `WorkbenchUIStyle` | `Shared/UI/WorkbenchUIStyle.swift` | Control text-role/colour tokens; composes `AppFontScale` + `AppSpacing`, must obey the rules above |
| `WorkbenchControlMetrics`, `WorkbenchInputWidth` | `ControlsSurface/WorkbenchControlLayout.swift` | Control sizing and spacing-relation tokens (VC-4, VC-6) |
