import { PONS_URL, TOKEN_CA } from "./config";

/** Fills [data-ca-value] / [data-ca-copy] / [data-pons-link] from src/config.ts. */
export function setupToken() {
  const ca = TOKEN_CA.trim();
  const valid = /^0x[0-9a-fA-F]{40}$/.test(ca);
  if (ca && !valid) {
    console.warn("[twofold] TOKEN_CA in src/config.ts is not a valid 0x address; showing TBA");
  }
  document.querySelectorAll<HTMLElement>("[data-ca-value]").forEach((el) => {
    if (!valid) return;
    el.textContent = ca;
    el.title = ca;
  });
  document.querySelectorAll<HTMLButtonElement>("[data-ca-copy]").forEach((b) => {
    b.disabled = !valid;
  });

  const pons = PONS_URL.trim();
  document.querySelectorAll<HTMLAnchorElement>("[data-pons-link]").forEach((a) => {
    if (pons.startsWith("https://")) {
      a.href = pons;
      a.target = "_blank";
      a.rel = "noopener";
      a.removeAttribute("aria-disabled");
    } else {
      a.title = "Link coming soon";
    }
  });
}

async function copyText(text: string) {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    const ta = document.createElement("textarea");
    ta.value = text;
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    document.body.appendChild(ta);
    ta.select();
    const ok = document.execCommand("copy");
    ta.remove();
    return ok;
  }
}

/** Buttons with data-copy-target="<id>" copy that element's text. */
export function setupCopyButtons() {
  document.querySelectorAll<HTMLButtonElement>("[data-copy-target]").forEach((btn) => {
    const label = btn.querySelector<HTMLElement>("[data-label]");
    const original = label?.textContent ?? "";
    btn.addEventListener("click", async () => {
      const src = document.getElementById(btn.dataset.copyTarget ?? "");
      const ok = await copyText(src?.textContent?.trim() ?? "");
      if (label) label.textContent = ok ? "Copied" : "Copy failed";
      window.setTimeout(() => {
        if (label) label.textContent = original;
      }, 1600);
    });
  });
}
