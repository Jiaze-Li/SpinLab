// Shared helpers for SpinLab cua-driver run_script flows.
// Opt in by placing `// @use-helpers` near the top of a flow; run_flow.sh prepends
// this file cleanly without polluting legacy flows that define their own locals.
const SL = (() => {
  const windows = async (pid) => {
    const r = await cua.listWindows({ pid });
    return Array.isArray(r) ? r : (r.windows || []);
  };

  const waitFor = async (label, read, { timeoutMs = 12000, intervalMs = 300 } = {}) => {
    const deadline = Date.now() + timeoutMs;
    let lastErr = null;
    while (Date.now() < deadline) {
      try {
        const value = await read();
        if (value) return value;
      } catch (e) {
        lastErr = e;
      }
      await cua.sleep(intervalMs);
    }
    throw new Error(`timeout waiting for ${label}` + (lastErr ? `: ${lastErr.message}` : ""));
  };

  const mainWindow = async (pid, title = "SpinLabGUITest", timeoutMs = 12000) => {
    return waitFor(
      `${title} main window`,
      async () => (await windows(pid)).find(w => w.title === title),
      { timeoutMs }
    );
  };

  const treeState = async (view, maxElements = 1100) => {
    return view.getState({ include_screenshot: false, max_elements: maxElements });
  };

  const tree = async (view, maxElements = 1100) => {
    return (await treeState(view, maxElements)).tree_markdown || "";
  };

  const shows = async (view, text, timeoutMs = 12000, maxElements = 1100) => {
    return waitFor(
      `text "${text}"`,
      async () => ((await tree(view, maxElements)).includes(text) ? true : null),
      { timeoutMs }
    );
  };

  const findById = async (view, id, { enabledOnly = false, prefix = false, textIncludes = null, maxElements = 1100 } = {}) => {
    const st = await treeState(view, maxElements);
    const md = st.tree_markdown || "";
    const lines = md.split("\n");
    for (const line of lines) {
      const matched = prefix
        ? line.includes(`[id=${id}`)
        : (line.includes(`[id=${id}]`) || line.includes(`[id=${id} `));
      if (!matched) continue;
      if (enabledOnly && /\benabled=false\b/i.test(line)) continue;
      if (textIncludes && !line.includes(textIncludes)) continue;
      const m = line.match(/^\s*-\s*\[(\d+)\]/);
      if (m && st.snapshot_id) {
        return { token: `${st.snapshot_id}:${m[1]}`, line, tree: md };
      }
    }
    return null;
  };

  const button = async (view, label) => {
    const matches = (await view.query({ role: "button", name: label })) || [];
    return matches.find(b => b.label === label) || null;
  };

  const press = async (view, label, timeoutMs = 12000) => {
    const b = await waitFor(`button "${label}"`, () => button(view, label), { timeoutMs });
    await view.click(b.element_token);
    return b;
  };

  const pressById = async (view, id, opts = {}) => {
    const item = await waitFor(`id "${id}"`, () => findById(view, id, { enabledOnly: true, ...opts }), { timeoutMs: opts.timeoutMs || 12000 });
    await view.click(item.token);
    return item;
  };

  const shot = async (view, shotsDir, name, maxElements = 500) => {
    if (!shotsDir) throw new Error("Set SPINLAB_GUI_SHOTS_DIR");
    const state = await view.getState({
      include_screenshot: true,
      max_elements: maxElements,
      screenshot_out_file: `${shotsDir}/${name}.png`,
    });
    if (!state.screenshot_file_path) throw new Error(`No screenshot for ${name}`);
    return state.screenshot_file_path;
  };

  // Clicks a point given in screen coordinates.
  const clickPoint = async (view, screenX, screenY) => {
    const state = await view.getState({ include_screenshot: true, max_elements: 50 });
    const b = state.window_bounds;
    const scale = (state.screenshot_width || b.width) / b.width;
    await view.click([Math.round((screenX - b.x) * scale), Math.round((screenY - b.y) * scale)]);
  };

  // Types into a text field, at the end of what it holds. It takes keys only after a pixel click, so the field is scrolled
  // into view if needed and clicked once its frame has stopped moving; then the text must be in it, else it is tried again. `is` picks the field by the JSON text of its query result:
  // its id, its placeholder or, for a filled field, its value.
  const typeInto = async (view, label, is, text) => {
    let seen = [];
    const find = async () => {
      seen = [];
      for (const role of ["textfield", "textarea"]) seen.push(...((await view.query({ role })) || []));
      return seen.find(f => is(JSON.stringify(f))) || null;
    };
    const fieldsSeen = () => `fields on the page: ${JSON.stringify(seen.map(f => [f.label, f.value])).slice(0, 600)}`;
    for (let i = 0; i < 12; i++) {
      let field;
      try {
        field = await waitFor(`field ${label}`, find);
      } catch (e) {
        throw new Error(`${e.message}; ${fieldsSeen()}`);
      }
      const state = await view.getState({ include_screenshot: true, max_elements: 50 });
      const b = state.window_bounds;
      const scale = (state.screenshot_width || b.width) / b.width;
      const x = field.frame.x + field.frame.w / 2 - b.x;
      const y = field.frame.y + field.frame.h / 2 - b.y;
      if (y > b.height - 30 || y < 60) {
        await view.scroll([Math.round(x * scale), Math.round(b.height / 2 * scale)], y < 60 ? "up" : "down", 3);
        await cua.sleep(500);
        continue;
      }
      await cua.sleep(300);
      const now = await find();
      if (!now || now.frame.x !== field.frame.x || now.frame.y !== field.frame.y) continue;
      await view.click([Math.round(x * scale), Math.round(y * scale)]);
      await cua.sleep(250);
      await view.typeText(text);
      await cua.sleep(300);
      await find();
      if (seen.some(f => String(f.value || "").includes(text))) return;
    }
    throw new Error(`could not type into field ${label}; ${fieldsSeen()}`);
  };

  const assertAllWindowsOnVD = async (pid, vdBounds, label = "windows") => {
    if (!vdBounds) return [];
    const parts = String(vdBounds).split(",").map(Number);
    if (parts.length !== 4 || parts.some(n => !Number.isFinite(n))) {
      throw new Error(`Invalid virtual display bounds for ${label}: ${vdBounds}`);
    }
    const [dx, dy, dw, dh] = parts;
    const ws = await windows(pid);
    const visible = ws.filter(w => w.is_on_screen !== false && w.bounds);
    if (visible.length === 0) {
      throw new Error(`No visible windows found while checking VD bounds (${label})`);
    }
    const checked = [];
    for (const w of visible) {
      const b = w.bounds;
      const wx = Number(b.x), wy = Number(b.y), ww = Number(b.width), wh = Number(b.height);
      const desc = `${w.window_id}:${Math.round(wx)},${Math.round(wy)},${Math.round(ww)},${Math.round(wh)}`;
      checked.push(desc);
      const ok = wx >= dx && wy >= dy && (wx + ww) <= (dx + dw) && (wy + wh) <= (dy + dh);
      if (!ok) {
        throw new Error(`Window outside virtual display during ${label}: ${desc} not inside ${vdBounds}`);
      }
    }
    return checked;
  };

  // Both result and display-unit checks start with the same five sweeps from resultWithoutChoosingRT.
  const analyzeThreeOmegaFixture = async (main) => {
    if (!(await button(main, "3w"))) await press(main, "Workbench");
    await press(main, "3w");
    await typeInto(main, "search", f => f.includes("workbench.searchField") || f.includes("e.g. PN20"), "3w PN501"); // an empty query is refused
    await pressById(main, "workbench.searchButton");
    // "Select All" is inside a menu. The "All devices" row does the same; it is no button, but lies midway between two.
    const rowButton = (label) => waitFor(`result row "${label}"`, async () =>
      ((await main.query({ role: "button", name: label })) || []).find(b => b.label.startsWith(label)));
    const above = (await rowButton("PN501 STO(001)")).frame;
    const below = (await rowButton("30deg")).frame;
    await clickPoint(main, below.x + below.w / 2, (above.y + above.h / 2 + below.y + below.h / 2) / 2);
    await pressById(main, "workbench.analyzeButton");
    await shows(main, "Analyzed 5 field-sweep file(s)", 30000, 1100);
    await main.setValue({ role: "popupbutton", name: "Tab" }, "Scaling Law");
  };

  return { windows, waitFor, mainWindow, treeState, tree, shows, findById, button, press, pressById, shot, clickPoint, typeInto, analyzeThreeOmegaFixture, assertAllWindowsOnVD };
})();
