# SpinLab Structure

This page defines the layers SpinLab is split into from file to result, what each layer may and may not do, and the one contract every measurement type follows. Each of the other specs covers one layer or one part of a layer (section 4). Every rule should follow from these layers; if a rule does not follow from them, change this page first. Known places where code does not match yet are listed in section 5; which caller gets new features is section 6.

## 1. Six Layers

Data moves in one direction only: the output of one layer is the input of the next. Each layer gets data only through the entry point of the layer below it, never skips a layer and never writes back.

| Layer | What it does | Input → output | What it must not do |
|---|---|---|---|
| L1 Read | Adapters read files; read Sample, Device and measurement type from the file name and folder names | File → raw table + suggested values | Never change the raw file; leave a value empty when it cannot be read, never guess |
| L2 Confirm and archive | The user confirms the suggested values; store the Source; write the standard Dataset through the mapping | Raw table + user confirmation → Source, Dataset | Unconfirmed values never enter the Library; no scientific computation |
| L3 Compute | One compute entry point per measurement type: fitting, extracting α/β/Hc, preparing the data for each plot | Dataset + explicit parameters → results + plot data | Never read page state, file paths or "last used" settings; never draw plots |
| L4 Render | The shared rendering pipeline: draws plot data as images and PDF | Plot data + display settings → plot | Never change numbers; display settings only change how it looks |
| L5 Callers | The agent command line, automation, publishing and the Workbench page pick data, give parameters and receive results (which caller gets new features: section 6) | User action or preset → calls L3, L4 | Never computes on its own; never holds a second copy of a computation |
| L6 Save | Saves Plots and Sample Results into the Library; publishes to the Web Library | Plots and results → Library records | A result counts as the current value only after the user confirms it; each kind of thing has exactly one save entry point |

UI → State → Logic → Storage in the code is how each layer is written internally (see [architecture/INDEX.md](../docs/architecture/INDEX.md)). L3 computation lives in `Workbench/Workflows/<Type>/Logic/`; the L5 page is the `UI/` and `State/` of the same folder.

## 2. Rules That Follow From the Layers

These are not extra rules; they follow directly from section 1:

- **Sample and device are read only from the file name and folder names** (L1) and are not written separately inside the data file; the order of precedence is in [01](01_PRODUCT_RULES.md).
- **Parsed values are only suggestions** (the L1 → L2 boundary): they enter the Library only after confirmation.
- **Computation is separate from the page** (L3 is separate from L5): the page holds only display state and controls; computation lives in the compute entry point.
- **The same input gives the same result** (L3 does not read page state): whoever calls it gets the same answer, which is why manual and automatic plots match.
- **Automation is not a second pipeline** (automation is just another L5 caller): it calls the same L3 and L4, then the same L6 save entry point.
- **A new instrument format adds only an adapter and a mapping** (touches only L1 and L2): it changes neither the standard table format nor the computation.
- **When unsure, say so** (every layer): when a value cannot be read, conflicts or is uncertain, stop and ask or give a warning.

## 3. One Contract for Every Measurement Type

Use this table when adding a measurement type or checking an existing one.

| Layer | Every type must have |
|---|---|
| L1 | An adapter for the file format (do not write a new one when an existing adapter can read it) |
| L2 | A mapping in the Rules Book: what each column means, its unit, and which meanings are needed for analysis |
| L3 | One compute entry point `<Type>PlotComputation`: Dataset and explicit parameters in, results and the data for each plot out; AFM is the reference |
| L4 | Uses the shared rendering pipeline, with no drawing code of its own |
| L5 | Every caller only calls the compute entry point; for each caller, a comparison test proves its result equals a direct call to the compute entry point. A new type is reached through the agent command line (section 6); it needs no Workbench page |
| L6 | Saves Plots and Sample Results through the Library's save entry point |

### Independent outputs and reuse

For new or changed paths, each output depends only on the inputs it needs. Pass values into L3.
Keep the run identity, cancellation and display state with the caller. Reuse one implementation
when the physical definition, units and failure policy agree. Share immutable intermediate
results within a run when the inputs and parameters match.

A failed prerequisite blocks only its dependants. Keep independent results available with
the failure reason. For example, a corrected curve can still be drawn when Hc extraction fails.
A failed render cannot invalidate a computed metric. A failed save must remain visible.
Never substitute an old result for a failed one or mix runs after a selection or Library change.

## 4. Which Layer Each Spec Covers

| Document | Layer |
|---|---|
| [01 Product rules](01_PRODUCT_RULES.md) | L1, L2, L6: import, confirmation, archiving, order of precedence, units, audit |
| [03 Data model](03_DATA_MODEL.md) | L2, L6: Sample, Source, Dataset, Plot, Sample Result and K1–K13 |
| [07 Standard table format](07_MEASUREMENT_TABLE_FORMAT.md) | Output of L2, input of L3 |
| [05 Plot rules](05_PLOT_RULES.md) | L4 |
| [04 UI rules](04_UI_RULES.md) | Look of the L5 pages |
| [06 Workbench controls](06_WORKBENCH_CONTROLS_UI.md) | L5 Workbench controls |
| [Web Library](../docs/WEB_LIBRARY.md) | L6 publishing |

L3 has no spec of its own; its contract is section 3 of this page, with `AFMPlotComputation` as the reference implementation.

## 5. Known Mismatches

Every measurement type (AFM, 3ω, AHE, IV, RT, XY rotation, RSM) has its compute entry point `<Type>PlotComputation` in `Logic/`, with a comparison test. No known mismatches remain (the last one, the 3ω RAHE tab building its plot data in State, was moved to `ThreeOmegaPlotComputation` in #630).

## 6. Which Caller Gets New Features

SpinLab is used mainly through AI agents: the researcher asks an agent a research question, the agent calls SpinLab, and the researcher judges and confirms ([Scientific Operations](../docs/SCIENCE_OPERATIONS.md)). Jack chose this split for the L5 callers:

- **New analysis goes to the agent command line** (`SpinLab --inbox-agent`, [Agent command line](../docs/architecture/inbox/AGENT_CLI.md)): a new analysis, plot, export or result is added as a command that calls the same L3, L4 and L6 entry points, not as a new Workbench control.
- **The desktop app keeps its current screens as a fallback.** Nothing is removed or dismantled: Inbox, Rules, Library, Workbench and Publish keep working as they do. Its active roles are taking files in (Inbox), confirming and adopting results, and manual checks. The Workbench's existing analysis stays usable when the researcher wants to work a plot by hand, but gets no new features; fixes that keep it working are still made.
- **Both callers stay equal** (section 2): the agent command line and the Workbench call the same entry points, so a plot made either way has the same numbers.

