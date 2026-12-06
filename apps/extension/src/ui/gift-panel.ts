// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Settings → Plan → "Have a Code?": a small panel to redeem a Liso Cloud gift code. The field
 * takes a code or a pasted link, previews what it gives (debounced), confirms with a button that
 * names the gift, and shows the result. Every network call goes through the background.
 */
import { giftCodesBuildEnabled } from "../lib/features.ts";
import {
  displayGiftInput,
  type GiftPlan,
  normalizeGiftCode,
  showGiftEntry,
} from "../lib/gift-code.ts";
import { t } from "../lib/i18n.ts";
import type { GiftPreviewData, GiftRedeemData, StatusData, UiRequest } from "../lib/messages.ts";
import { LISO_CLOUD_URL } from "../lib/settings.ts";
import { ApiError, errorText } from "./api.ts";
import { clear, h } from "./dom.ts";
import { icon } from "./icons.ts";

type Call = <T>(req: UiRequest) => Promise<T>;

export interface PlanSectionOptions {
  status: StatusData;
  call: Call;
  /** Build flag (defaults to this build's). */
  buildEnabled?: boolean;
  /** Preview debounce (tests pass 0). */
  debounceMs?: number;
}

function sameOrigin(a: string | null, b: string): boolean {
  if (!a) return false;
  try {
    return new URL(a).origin === new URL(b).origin;
  } catch {
    return false;
  }
}

function duration(months: number): string {
  if (months > 0 && months % 12 === 0) {
    const years = months / 12;
    return years === 1 ? t("gift_duration_year") : t("gift_duration_years", [String(years)]);
  }
  return months === 1 ? t("gift_duration_month") : t("gift_duration_months", [String(months)]);
}

function planName(plan: GiftPlan): string {
  if (plan === "lifetime") return t("gift_plan_lifetime");
  return plan === "families" ? t("gift_plan_families") : t("gift_plan_premium");
}

/** "3 months of Liso Premium", "1 year of Liso Families (you and 5 others)", "Liso Lifetime". */
export function giftPreviewText(p: { plan: GiftPlan; months: number | null }): string {
  if (p.plan === "lifetime" || p.months === null) return planName(p.plan);
  return p.plan === "families"
    ? t("gift_preview_families", [duration(p.months)])
    : t("gift_preview_premium", [duration(p.months)]);
}

/** "Liso Premium until <date>", or "Liso Lifetime. Yours for life." */
export function giftResultText(r: Pick<GiftRedeemData, "plan" | "endsAt">): string {
  if (r.plan === "lifetime" || r.endsAt === null) return t("gift_result_lifetime");
  return t("gift_result_until", [planName(r.plan), new Date(r.endsAt).toLocaleDateString()]);
}

/** One friendly line per gift refusal; other errors use the shared messages. */
export function giftErrorText(err: unknown): string {
  const code = err instanceof ApiError ? err.code : (err as { code?: unknown })?.code;
  switch (code) {
    case "gift_invalid":
      return t("gift_error_invalid");
    case "gift_already_redeemed":
      return t("gift_error_already_redeemed");
    case "gift_not_needed":
      return t("gift_error_not_needed");
    case "gift_unavailable":
      return t("gift_error_unavailable");
    case "rate_limited":
      return t("gift_error_rate_limited");
    default:
      return errorText(err);
  }
}

function giftHeader(): HTMLElement {
  return h(
    "div",
    { class: "sec-head" },
    h("span", { class: "sec-icon" }, icon("gift", 15)),
    h("h2", { text: t("gift_section_plan") }),
  );
}

/**
 * The Plan section with "Have a Code?", or null when the entry must not show (build flag off,
 * not on Liso Cloud, or the server's availability answer is no or failed).
 */
export async function planSection(o: PlanSectionOptions): Promise<HTMLElement | null> {
  const { status, call } = o;
  const buildEnabled = o.buildEnabled ?? giftCodesBuildEnabled();
  const cloud = sameOrigin(status.serverUrl, LISO_CLOUD_URL);
  if (!showGiftEntry({ buildEnabled, enrolled: status.enrolled, cloud, available: true }))
    return null;
  const available = await call<boolean>({ type: "gift.availability" }).catch(() => false);
  if (!showGiftEntry({ buildEnabled, enrolled: status.enrolled, cloud, available: !!available }))
    return null;

  const section = h("section", { class: "gift" });
  const debounceMs = o.debounceMs ?? 400;

  const showResult = (r: GiftRedeemData) => {
    clear(section);
    section.append(
      giftHeader(),
      h("p", { class: "gift-result", text: t("gift_result_title") }),
      h("p", { class: "gift-result-plan", text: giftResultText(r) }),
    );
    if (r.alsoSubscribed)
      section.append(h("p", { class: "muted", text: t("gift_also_subscribed") }));
  };

  const openPanel = () => {
    clear(section);
    const input = h("input", {
      class: "input",
      type: "text",
      autocomplete: "off",
      spellcheck: false,
      placeholder: t("gift_field_placeholder"),
      attrs: { "aria-label": t("gift_field_label"), autocapitalize: "characters" },
    });
    const preview = h("div", { class: "muted gift-preview", attrs: { role: "status" } });
    const err = h("div", { class: "error", attrs: { role: "alert" } });
    const confirm = h("button", {
      class: "btn primary",
      type: "submit",
      text: t("gift_redeem"),
      disabled: true,
    });
    let label = t("gift_redeem");
    let seq = 0;
    let timer: ReturnType<typeof setTimeout> | null = null;

    const reset = () => {
      preview.textContent = "";
      err.textContent = "";
      confirm.disabled = true;
      label = t("gift_redeem");
      confirm.textContent = label;
    };

    const runPreview = async (mine: number) => {
      preview.textContent = t("gift_checking");
      try {
        const p = await call<GiftPreviewData>({ type: "gift.preview", code: input.value });
        if (mine !== seq) return;
        if (!p.valid) {
          preview.textContent = "";
          err.textContent = t("gift_error_invalid");
          return;
        }
        const text = giftPreviewText(p);
        preview.textContent = text;
        label = t("gift_redeem_named", [text]);
        confirm.textContent = label;
        confirm.disabled = !status.unlocked;
        if (!status.unlocked) err.textContent = t("gift_locked_hint");
      } catch (ex) {
        if (mine !== seq) return;
        preview.textContent = "";
        err.textContent = giftErrorText(ex);
      }
    };

    input.addEventListener("input", () => {
      const shown = displayGiftInput(input.value);
      if (shown !== input.value) input.value = shown;
      seq++;
      if (timer) clearTimeout(timer);
      reset();
      if (!normalizeGiftCode(input.value)) return;
      const mine = seq;
      timer = setTimeout(() => void runPreview(mine), debounceMs);
    });

    const form = h(
      "form",
      {},
      h("div", { class: "field" }, h("label", { text: t("gift_field_label") }), input),
      preview,
      err,
      h(
        "div",
        { class: "row" },
        h("button", {
          class: "btn",
          type: "button",
          text: t("actionCancel"),
          on: {
            click: () => {
              seq++;
              if (timer) clearTimeout(timer);
              render();
            },
          },
        }),
        h("span", { class: "spacer" }),
        confirm,
      ),
    );
    form.addEventListener("submit", async (e) => {
      e.preventDefault();
      if (confirm.disabled) return;
      err.textContent = "";
      confirm.disabled = true;
      confirm.textContent = t("statusWorking");
      try {
        showResult(await call<GiftRedeemData>({ type: "gift.redeem", code: input.value }));
      } catch (ex) {
        err.textContent = giftErrorText(ex);
        confirm.disabled = false;
        confirm.textContent = label;
      }
    });
    section.append(giftHeader(), form);
    input.focus();
  };

  const render = () => {
    clear(section);
    section.append(
      giftHeader(),
      h("button", { class: "btn", text: t("gift_have_code"), on: { click: openPanel } }),
    );
  };
  render();
  return section;
}
