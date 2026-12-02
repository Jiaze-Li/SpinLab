// Shared by the New Sample page and the Add Layer / Edit page. Draws one published Growth form definition
// (data/new_sample_form.json -> growthForms[...], produced by SpinLab from the Tag Dictionary and the Rules Book)
// and reads the raw text back. It carries no Tag semantics: no aliases, no units conversion, no PLD field list.
(function () {
  function esc(value) {
    return String(value)
      .replaceAll("&", "&amp;")
      .replaceAll("<", "&lt;")
      .replaceAll(">", "&gt;")
      .replaceAll('"', "&quot;");
  }

  function fieldHtml(field, value) {
    const id = `gf-${field.tag}`;
    const label = `${esc(field.label)}${field.required ? " *" : ""}`;
    const unit = field.unit ? `<span class="field-unit">${esc(field.unit)}</span>` : "";
    let control;
    if (field.kind === "date") {
      control = `<input id="${id}" type="date" value="${esc(value ?? "")}" />`;
    } else if (field.kind === "boolean") {
      const pick = (v, text) => `<option value="${v}"${value === v ? " selected" : ""}>${text}</option>`;
      control = `<select id="${id}">${pick("", "Unknown")}${pick("yes", "Yes")}${pick("no", "No")}</select>`;
    } else if (Array.isArray(field.options) && field.options.length > 0) {
      const options = field.options.slice();
      // A stored value that is no longer an option stays visible (history is never hidden).
      if (value && !options.includes(value)) options.unshift(value);
      control = `<select id="${id}"><option value="">None</option>${options
        .map((name) => `<option value="${esc(name)}"${name === value ? " selected" : ""}>${esc(name)}</option>`)
        .join("")}</select>`;
    } else {
      const mode = field.kind === "double" || field.kind === "integer" ? ' inputmode="decimal"' : "";
      const placeholder = field.default ? ` placeholder="Default ${esc(field.default)}"` : "";
      control = `<input id="${id}" type="text"${mode}${placeholder} value="${esc(value ?? "")}" />`;
    }
    return `<label class="field"><span class="field-label">${label}</span><span class="field-input">${control}${unit}</span></label>`;
  }

  window.GrowthForm = {
    esc,
    // Fills `container` with the fields of `form`. `values` maps tag -> text (prefill for Edit, or defaults).
    render(container, form, values) {
      const initial = values ?? {};
      container.innerHTML = form.fields
        .map((field) => fieldHtml(field, initial[field.tag] ?? field.default ?? ""))
        .join("");
    },
    // The raw text per tag as typed (blank = not given) and the labels of missing required fields.
    read(container, form) {
      const growth = {};
      const missing = [];
      for (const field of form.fields) {
        const element = container.querySelector(`#gf-${field.tag}`);
        const text = (element ? element.value : "").trim();
        if (text) growth[field.tag] = text;
        else if (field.required) missing.push(field.label);
      }
      return { growth, missing };
    },
    // A stored canonical value as text for the form.
    text(value) {
      if (value === null || value === undefined) return "";
      if (value === true) return "yes";
      if (value === false) return "no";
      return String(value);
    },
    makeSubmissionId() {
      if (window.crypto && typeof window.crypto.randomUUID === "function") return window.crypto.randomUUID();
      const bytes = new Uint8Array(16);
      window.crypto.getRandomValues(bytes);
      return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
    },
    // Submissions made from this phone are remembered so the page can say whether SpinLab has stored them.
    SUBMISSIONS_KEY: "spinlab-growth-submissions",
    remember(entry) {
      try {
        const list = JSON.parse(localStorage.getItem(this.SUBMISSIONS_KEY) ?? "[]");
        if (!list.some((item) => item.id === entry.id)) list.unshift(entry);
        localStorage.setItem(this.SUBMISSIONS_KEY, JSON.stringify(list.slice(0, 20)));
      } catch {
        // Storage unavailable: the submission itself is unaffected.
      }
    },
    remembered() {
      try {
        return JSON.parse(localStorage.getItem(this.SUBMISSIONS_KEY) ?? "[]");
      } catch {
        return [];
      }
    },
    // "Waiting for SpinLab" until a published growth lists the submission ID, then "In the Library".
    statusOf(entry, growths) {
      return (growths ?? []).some((g) => (g.operationIds ?? []).includes(entry.id)) ? "In the Library" : "Waiting for SpinLab";
    },
  };
})();
