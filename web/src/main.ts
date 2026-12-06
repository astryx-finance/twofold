import "./style.css";
import { setupCopyButtons, setupToken } from "./token";
import { ICONS } from "./icons";
import { VAULT_ADDRESS } from "./config";

// ?still turns animations off (handy for screenshots)
if (new URLSearchParams(location.search).has("still")) document.documentElement.classList.add("still");
const reduce =
  document.documentElement.classList.contains("still") ||
  window.matchMedia("(prefers-reduced-motion: reduce)").matches;

setupToken();
setupCopyButtons();

// network row under the hero
const NETS: [string, string][] = [
  [ICONS.chain, "Robinhood Chain"],
  [ICONS.evm, "Any EVM chain (Cancun)"],
  [ICONS.local, "Local anvil"],
];
const nets = document.querySelector<HTMLUListElement>("[data-logos]");
if (nets) nets.innerHTML = NETS.map(([i, n]) => `<li>${i}<span>${n}</span></li>`).join("");

// signers around the signer tile: terminal, libraries, hardware wallet, keystore
const row = document.querySelector<HTMLUListElement>("[data-signer-row]");
if (row) row.innerHTML = [ICONS.terminal, ICONS.code, ICONS.device, ICONS.key].map((i) => `<li>${i}</li>`).join("");

// hero command box: builds the status command locally, nothing leaves the page
const cmd = document.querySelector<HTMLElement>("[data-cmd]");
if (cmd) {
  const input = cmd.querySelector<HTMLInputElement>("[data-cmd-addr]")!;
  const out = cmd.querySelector<HTMLElement>("[data-cmd-out]")!;
  const hint = cmd.querySelector<HTMLElement>("[data-cmd-hint]")!;
  const copy = cmd.querySelector<HTMLButtonElement>("[data-cmd-copy]")!;
  const render = () => {
    const v = input.value.trim();
    const ok = /^0x[0-9a-fA-F]{40}$/.test(v);
    out.textContent = `$ twofold status --vault ${VAULT_ADDRESS} --depositor ${ok ? v : "<YOUR_ADDRESS>"}`;
    hint.textContent = v && !ok ? "Not a 0x address yet" : "";
    cmd.classList.toggle("ready", ok);
  };
  input.addEventListener("input", render);
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(out.textContent!.replace(/^\$ /, ""));
      copy.classList.add("done");
      window.setTimeout(() => copy.classList.remove("done"), 1200);
    } catch {
      /* clipboard blocked: the command stays selectable */
    }
  });
}

// flow: cycle through the three requests and update the orb and the result card
const STEPS = [
  {
    chip: "record saved locally",
    title: "Record · nonce 0",
    rows: [
      ["d-blue", "commitment", "0x0be1…40ab"],
      ["d-green", "stored at", ".twofold/records"],
    ],
  },
  {
    chip: "status: ready",
    title: "Status · vault 0xC7Fc…1B37",
    rows: [
      ["d-green", "ready_to_withdraw", "yes"],
      ["d-blue", "pending intent", "none"],
    ],
  },
  {
    chip: "2 calldatas",
    title: "Withdrawal · nonce 0 → 1",
    rows: [
      ["d-blue", "1 · announce", "0xf6e4a721…"],
      ["d-violet", "2 · reveal", "0x961af102…"],
    ],
  },
];
const asks = [...document.querySelectorAll<HTMLLIElement>("[data-ask]")];
const chip = document.querySelector<HTMLElement>("[data-orb-chip]");
const outTitle = document.querySelector<HTMLElement>("[data-out-title]");
const outRows = document.querySelector<HTMLElement>("[data-out-rows]");
if (asks.length && chip && outTitle && outRows) {
  let cur = 0;
  let auto = !reduce;
  const show = (k: number) => {
    cur = k;
    asks.forEach((a, i) => a.classList.toggle("on", i === k));
    const s = STEPS[k];
    chip.textContent = s.chip;
    outTitle.textContent = s.title;
    outRows.innerHTML = s.rows.map(([c, a, b]) => `<p><i class="dot ${c}"></i>${a}<em>${b}</em></p>`).join("");
    document.querySelector(".flow")?.classList.remove("pulse");
    requestAnimationFrame(() => document.querySelector(".flow")?.classList.add("pulse"));
  };
  asks.forEach((a, i) =>
    a.addEventListener("click", () => {
      auto = false;
      show(i);
    })
  );
  show(0);
  window.setInterval(() => auto && !document.hidden && show((cur + 1) % STEPS.length), 3200);
}
