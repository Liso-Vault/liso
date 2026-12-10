// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Login, card and identity field detection. Pure DOM heuristics (autocomplete tokens first, then
 * name/id/label text); no network, no page script access. Fields inside open shadow roots (web
 * components) are found too; closed shadow roots stay closed.
 */
import type { FillSlot } from "../lib/items.ts";

export type LoginFormKind = "login" | "signup" | "change" | "username";

export interface LoginForm {
  form: HTMLFormElement | null;
  /** What the fields were grouped by: the `<form>`, or the page body for form-less logins. */
  root: Element;
  username: HTMLInputElement | null;
  /** The current password (login / change forms). */
  password: HTMLInputElement | null;
  /** New (and confirm) password fields on sign-up / change forms. */
  newPasswords: HTMLInputElement[];
  kind: LoginFormKind;
}

const TEXTLIKE = new Set(["", "text", "email", "tel", "url", "number"]);
const SKIP_TYPES = new Set([
  "hidden",
  "submit",
  "button",
  "reset",
  "image",
  "file",
  "checkbox",
  "radio",
  "range",
  "color",
  "date",
  "month",
  "week",
  "time",
  "datetime-local",
  "search",
]);

const USER_RE =
  /user|login|e-?mail|mail|account|identifier|phone|mobile|uname|signin|nick|benutzer|usuario|correo/i;
const NOT_USER_RE =
  /search|query|captcha|otp|totp|2fa|mfa|one.?time|verif|code|coupon|promo|zip|postal|city|first.?name|last.?name|address|amount/i;
const OTP_RE = /otp|totp|2fa|mfa|one.?time|verification.?code|auth.?code|security.?code|token/i;
const NEWSLETTER_RE = /newsletter|subscribe|updates|mailing/i;
const NEW_PW_RE = /new|confirm|repeat|retype|again|create|register|signup|sign.?up|verify/i;
const CURRENT_PW_RE = /current|old|existing/i;
/** Name / label hints of a password typed into a masked text input (`-webkit-text-security`). */
const PASSWORD_HINT_RE =
  /pass(word|wd)?|pwd|senha|passwort|contrase|mot.?de.?passe|wachtwoord|has[lł]o|parol|пароль|密码|密碼|パスワード|비밀번호/i;

function text(el: HTMLInputElement): string {
  const label = el.labels?.[0]?.textContent ?? "";
  return [
    el.name,
    el.id,
    el.getAttribute("placeholder"),
    el.getAttribute("aria-label"),
    label,
    el.className,
  ]
    .filter(Boolean)
    .join(" ");
}

function autocompleteTokens(el: HTMLInputElement | HTMLSelectElement): string[] {
  return (el.getAttribute("autocomplete") ?? "").toLowerCase().split(/\s+/).filter(Boolean);
}

export function isUsable(el: HTMLInputElement): boolean {
  return !el.disabled && !el.readOnly && !SKIP_TYPES.has(el.type.toLowerCase());
}

// --------------------------------------------------------------------- shadow DOM helpers

/** The parent across shadow boundaries (a shadow root's children belong to its host). */
function composedParent(n: Node): Node | null {
  const p = n.parentNode;
  return p && typeof ShadowRoot !== "undefined" && p instanceof ShadowRoot ? p.host : p;
}

/** True when `node` is `ancestor` or inside it, counting open shadow trees as inside their host. */
export function composedContains(ancestor: Node, node: Node): boolean {
  for (let cur: Node | null = node; cur; cur = composedParent(cur))
    if (cur === ancestor) return true;
  return false;
}

/** `Element.closest` that keeps climbing from a shadow root to its host. */
export function composedClosest(el: Element, selector: string): Element | null {
  for (let cur: Element | null = el; cur; ) {
    const hit = cur.closest(selector);
    if (hit) return hit;
    const root = cur.getRootNode();
    cur = typeof ShadowRoot !== "undefined" && root instanceof ShadowRoot ? root.host : null;
  }
  return null;
}

/** Visits every element under `root` in tree order, descending into open shadow roots. */
function walk(root: ParentNode, visit: (el: Element) => void, roots: ShadowRoot[]): void {
  const host = root instanceof Element ? root : null;
  if (host?.shadowRoot) {
    roots.push(host.shadowRoot);
    walk(host.shadowRoot, visit, roots);
  }
  for (const el of root.querySelectorAll("*")) {
    visit(el);
    const sr = el.shadowRoot;
    if (sr) {
      roots.push(sr);
      walk(sr, visit, roots);
    }
  }
}

/** Every element under `root` (including open shadow trees) that matches `selector`. */
export function deepQueryAll<T extends Element = Element>(root: ParentNode, selector: string): T[] {
  const out: T[] = [];
  walk(root, (el) => el.matches(selector) && out.push(el as T), []);
  return out;
}

/** The focused element, looking inside open shadow roots. */
export function deepActiveElement(doc: Document): Element | null {
  let a: Element | null = doc.activeElement;
  while (a?.shadowRoot?.activeElement) a = a.shadowRoot.activeElement;
  return a;
}

/** Inputs and selects (in tree order) and the open shadow roots of a document. */
export interface PageFields {
  inputs: HTMLInputElement[];
  controls: (HTMLInputElement | HTMLSelectElement)[];
  roots: ShadowRoot[];
}

export function collectFields(doc: Document): PageFields {
  const inputs: HTMLInputElement[] = [];
  const controls: (HTMLInputElement | HTMLSelectElement)[] = [];
  const roots: ShadowRoot[] = [];
  walk(
    doc,
    (el) => {
      if (el instanceof HTMLInputElement) {
        inputs.push(el);
        controls.push(el);
      } else if (el instanceof HTMLSelectElement) controls.push(el);
    },
    roots,
  );
  return { inputs, controls, roots };
}

// --------------------------------------------------------------------- password fields

/**
 * Inputs Liso has seen as password fields. A "show password" toggle flips the field to
 * `type=text`; it is still the password the user is typing, so it stays a password field.
 */
const knownPasswords = new WeakSet<HTMLInputElement>();

/** Marks an input as a (revealed) password field, e.g. one a page swapped in for the original. */
export function rememberPasswordField(el: HTMLInputElement): void {
  knownPasswords.add(el);
}

function maskedText(el: HTMLInputElement): boolean {
  const view = el.ownerDocument.defaultView;
  if (!view) return false;
  const cs = view.getComputedStyle(el) as CSSStyleDeclaration & { webkitTextSecurity?: string };
  const v = cs.getPropertyValue("-webkit-text-security") || cs.webkitTextSecurity || "";
  return !!v && v !== "none" && v !== "initial";
}

export function isPasswordField(el: HTMLInputElement): boolean {
  const type = el.type.toLowerCase();
  const ac = autocompleteTokens(el);
  if (type === "password" || ac.includes("current-password") || ac.includes("new-password")) {
    knownPasswords.add(el);
    return true;
  }
  if (type !== "text") return false;
  // Revealed with a "show password" toggle (and not since turned into a username field).
  if (knownPasswords.has(el) && !ac.includes("username") && !ac.includes("email")) return true;
  // A text input masked with CSS, which some sites use instead of type=password.
  if (PASSWORD_HINT_RE.test(text(el)) && maskedText(el)) {
    knownPasswords.add(el);
    return true;
  }
  return false;
}

export function isOtpField(el: HTMLInputElement): boolean {
  if (autocompleteTokens(el).includes("one-time-code")) return true;
  return OTP_RE.test(`${el.name} ${el.id} ${el.getAttribute("aria-label") ?? ""}`);
}

function usernameScore(el: HTMLInputElement, distance: number): number {
  if (!TEXTLIKE.has(el.type.toLowerCase()) || isOtpField(el)) return -100;
  const ac = autocompleteTokens(el);
  let s = 0;
  if (ac.includes("username")) s += 12;
  if (ac.includes("email")) s += 10;
  if (ac.includes("tel")) s += 3;
  if (el.type.toLowerCase() === "email") s += 6;
  const tx = text(el);
  if (USER_RE.test(tx)) s += 5;
  if (NOT_USER_RE.test(tx)) s -= 12;
  s -= Math.min(distance, 5);
  return s;
}

function scope(el: Element): Element {
  return composedClosest(el, "form") ?? el.ownerDocument.body ?? el.ownerDocument.documentElement;
}

const SUBMIT_SELECTOR = 'button, input[type="submit"], input[type="image"], [role="button"]';

function hasSubmitControl(root: Element, roots: readonly ShadowRoot[]): boolean {
  if (root.querySelector(SUBMIT_SELECTOR)) return true;
  return roots.some((r) => composedContains(root, r.host) && !!r.querySelector(SUBMIT_SELECTOR));
}

function pickUsername(
  inputs: HTMLInputElement[],
  before: HTMLInputElement | null,
): HTMLInputElement | null {
  const end = before ? inputs.indexOf(before) : inputs.length;
  let best: HTMLInputElement | null = null;
  let bestScore = -1;
  for (let i = 0; i < end; i++) {
    const el = inputs[i];
    if (!el || isPasswordField(el)) continue;
    const s = usernameScore(el, end - 1 - i);
    if (s > bestScore) {
      best = el;
      bestScore = s;
    }
  }
  return best;
}

/** Finds login / sign-up / change-password / username-first forms in a document. */
export function detectLoginForms(
  doc: Document,
  fields: PageFields = collectFields(doc),
): LoginForm[] {
  const out: LoginForm[] = [];
  const seen = new Set<Element>();
  const all = fields.inputs.filter(isUsable);
  const inputsIn = (root: Element) => all.filter((i) => composedContains(root, i));
  for (const pw of all.filter(isPasswordField)) {
    const root = scope(pw);
    if (seen.has(root)) continue;
    seen.add(root);
    const inputs = inputsIn(root);
    const pws = inputs.filter(isPasswordField);
    const current: HTMLInputElement[] = [];
    const fresh: HTMLInputElement[] = [];
    for (const p of pws) {
      const ac = autocompleteTokens(p);
      if (ac.includes("new-password")) fresh.push(p);
      else if (ac.includes("current-password")) current.push(p);
      else if (CURRENT_PW_RE.test(text(p))) current.push(p);
      else if (NEW_PW_RE.test(text(p))) fresh.push(p);
      else if (pws.length >= 3 && current.length === 0) current.push(p);
      else if (pws.length >= 2) fresh.push(p);
      else current.push(p);
    }
    const first = pws[0] ?? null;
    const username = pickUsername(inputs, first);
    const kind: LoginFormKind =
      current.length && fresh.length ? "change" : fresh.length ? "signup" : "login";
    out.push({
      form: root instanceof HTMLFormElement ? root : null,
      root,
      username,
      password: current[0] ?? null,
      newPasswords: fresh,
      kind,
    });
  }
  // Username-first steps (Google, Microsoft, ...): an identifier field and a button, no password.
  for (const el of all) {
    if (isPasswordField(el)) continue;
    const root = scope(el);
    if (seen.has(root)) continue;
    const ac = autocompleteTokens(el);
    const inputs = inputsIn(root).filter((i) => !isOtpField(i));
    const strong = ac.includes("username");
    // Without an explicit `username` hint, only a lone email/identifier field in a form counts,
    // and never a newsletter box.
    const weak =
      root instanceof HTMLFormElement &&
      inputs.length === 1 &&
      (el.type === "email" || ac.includes("email") || USER_RE.test(text(el))) &&
      !NEWSLETTER_RE.test(`${root.textContent ?? ""} ${text(el)} ${root.action}`);
    if (!strong && !weak) continue;
    if (!hasSubmitControl(root, fields.roots)) continue;
    if (inputs.length > 3) continue; // a profile or checkout form, not a sign-in step
    seen.add(root);
    out.push({
      form: root instanceof HTMLFormElement ? root : null,
      root,
      username: el,
      password: null,
      newPasswords: [],
      kind: "username",
    });
  }
  return out;
}

// --------------------------------------------------------------------- two-step sign-ins

const EMAIL_RE = /^[^\s@<>()"',;:]+@[^\s@<>()"',;:]+\.[^\s@<>()"',;:]{2,}$/;
const PHONE_RE = /^\+?[\d\s().-]{6,20}$/;
const TOKEN_RE = /^[A-Za-z0-9+/=_-]{32,}$/;
const USERNAME_NAME_RE = /user|login|e-?mail|identifier|account|phone|uname/i;
const IDENTITY_ATTR_RE = /user|e-?mail|identifier|account|profile|display.?name|login/i;

/** A plausible username value: an email, a phone number or (when `loose`) a short handle. */
function identifierLike(v: string, loose: boolean): boolean {
  if (!v || v.length > 128 || /[*•●]/.test(v)) return false;
  if (EMAIL_RE.test(v) || PHONE_RE.test(v)) return true;
  return loose && v.length <= 64 && !/\s/.test(v) && !TOKEN_RE.test(v);
}

/**
 * The username a password-only step carries without a fillable username field: a hidden or
 * read-only input (`autocomplete=username`, `type=email` or a username-like name), else an
 * email address shown as text next to the password field (Microsoft, Amazon, ...).
 */
export function stepUsername(form: LoginForm): string | null {
  let best: { v: string; score: number } | null = null;
  for (const el of deepQueryAll<HTMLInputElement>(form.root, "input")) {
    if (isPasswordField(el) || isOtpField(el)) continue;
    const v = el.value.trim();
    if (!v) continue;
    const ac = autocompleteTokens(el);
    const score = ac.includes("username")
      ? 3
      : ac.includes("email") || el.type.toLowerCase() === "email"
        ? 2
        : USERNAME_NAME_RE.test(`${el.name} ${el.id}`) && !NOT_USER_RE.test(text(el))
          ? 1
          : 0;
    if (!score || !identifierLike(v, score === 3)) continue;
    if (!best || score > best.score) best = { v, score };
  }
  if (best) return best.v;
  const anchor = form.password ?? form.newPasswords[0] ?? null;
  if (!anchor) return null;
  // The nearest small container around the password field (the sign-in card, which may be
  // bigger than the <form>): a leaf element whose whole text is an email address. A sentence
  // that merely mentions one, like a support address, never counts.
  let box: Element | null = null;
  for (let cur = composedParent(anchor), i = 0; cur && i < 6; cur = composedParent(cur), i++) {
    if (!(cur instanceof Element) || cur === cur.ownerDocument.body) break;
    if ((cur.textContent ?? "").length > 3000) break;
    box = cur;
  }
  if (!box) return null;
  let fallback: string | null = null;
  for (const el of deepQueryAll(box, "*")) {
    if (el.children.length || el.closest("a[href^='mailto:'], script, style, template")) continue;
    const v = (el.textContent ?? "").trim();
    if (!EMAIL_RE.test(v) || /[*•●]/.test(v)) continue;
    const attrs = `${el.id} ${el.getAttribute("class") ?? ""} ${el.getAttribute("data-testid") ?? ""}`;
    if (IDENTITY_ATTR_RE.test(attrs)) return v;
    fallback ??= v;
  }
  return fallback;
}

// --------------------------------------------------------------------- submit controls

/**
 * What a click on a control means for a login form: a real submit, a password reveal toggle,
 * a way out of the form (forgot password, social sign-in, cancel, sign up instead, ...) or
 * something Liso cannot tell.
 */
export type ControlRole = "submit" | "toggle" | "away" | "unknown";

const words = (list: string[]) =>
  new RegExp(`(^|[^\\p{L}\\p{N}])(${list.join("|")})($|[^\\p{L}\\p{N}])`, "iu");
const anywhere = (list: string[]) => new RegExp(list.join("|"), "iu");

const TOGGLE_RE = words([
  "show",
  "hide",
  "reveal",
  "toggle",
  "unmask",
  "mostrar",
  "ocultar",
  "afficher",
  "masquer",
  "anzeigen",
  "ausblenden",
  "einblenden",
  "verbergen",
  "tonen",
  "mostra",
  "nascondi",
  "pokaż",
  "ukryj",
  "показать",
  "скрыть",
  "göster",
  "gizle",
  "visa",
  "dölj",
  "vis",
  "skjul",
  "näytä",
  "piilota",
  "zobrazit",
  "skrýt",
]);
const TOGGLE_ANY_RE = anywhere([
  "表示",
  "非表示",
  "显示",
  "隐藏",
  "顯示",
  "隱藏",
  "표시",
  "숨기기",
]);

const AWAY_WORDS = [
  "forgot",
  "forgotten",
  "trouble",
  "help",
  "can't",
  "cannot",
  "recover",
  "cancel",
  "back",
  "close",
  "clear",
  "remember",
  "with",
  "google",
  "facebook",
  "apple",
  "microsoft",
  "github",
  "twitter",
  "linkedin",
  "yahoo",
  "amazon",
  "sso",
  "saml",
  "passkey",
  "passkeys",
  "magic link",
  "email me",
  "send code",
  "use a code",
  "another account",
  "other account",
  "switch account",
  "different account",
  "olvidaste",
  "olvidé",
  "esqueceu",
  "esqueci",
  "oublié",
  "vergessen",
  "dimenticata",
  "vergeten",
  "nie pamiętasz",
  "забыли",
  "unuttum",
  "cancelar",
  "annuler",
  "abbrechen",
  "annulla",
  "annuleren",
  "anuluj",
  "отмена",
  "iptal",
  "volver",
  "voltar",
  "retour",
  "zurück",
  "indietro",
  "terug",
  "con",
  "com",
  "avec",
  "mit",
  "met",
];
/** "Reset password" leaves a login form but submits a change-password form. */
const AWAY_LOGIN_RE = words([...AWAY_WORDS, "reset"]);
const AWAY_RE = words(AWAY_WORDS);
const AWAY_ANY_RE = anywhere(["忘れ", "忘记", "忘記", "잊", "キャンセル", "取消", "취소"]);

const COMMON_SUBMIT = [
  "continue",
  "next",
  "submit",
  "ok",
  "done",
  "proceed",
  "go",
  "confirm",
  "verify",
  "continuar",
  "siguiente",
  "enviar",
  "próximo",
  "avançar",
  "continuer",
  "suivant",
  "valider",
  "envoyer",
  "weiter",
  "fortfahren",
  "absenden",
  "bestätigen",
  "continua",
  "avanti",
  "invia",
  "doorgaan",
  "volgende",
  "verder",
  "dalej",
  "kontynuuj",
  "далее",
  "продолжить",
  "далі",
  "продовжити",
  "devam",
  "ileri",
  "fortsätt",
  "nästa",
  "fortsæt",
  "næste",
  "fortsett",
  "neste",
  "jatka",
  "seuraava",
  "pokračovat",
  "další",
  "pokračovať",
  "ďalej",
  "tovább",
  "folytatás",
  "continuă",
  "înainte",
  "συνέχεια",
  "επόμενο",
  "המשך",
  "הבא",
  "التالي",
  "متابعة",
  "tiếp tục",
  "tiếp theo",
  "lanjut",
  "lanjutkan",
  "berikutnya",
  "seterusnya",
];
const LOGIN_SUBMIT = [
  "sign in",
  "sign-in",
  "signin",
  "log in",
  "log-in",
  "login",
  "log on",
  "logon",
  "enter",
  "iniciar sesión",
  "iniciar sessão",
  "entrar",
  "acceder",
  "ingresar",
  "se connecter",
  "connexion",
  "s'identifier",
  "anmelden",
  "einloggen",
  "accedi",
  "entra",
  "inloggen",
  "aanmelden",
  "zaloguj",
  "zaloguj się",
  "войти",
  "вход",
  "увійти",
  "giriş",
  "giriş yap",
  "oturum aç",
  "logga in",
  "log ind",
  "logg inn",
  "kirjaudu",
  "přihlásit",
  "prihlásiť",
  "bejelentkezés",
  "conectare",
  "autentificare",
  "σύνδεση",
  "התחבר",
  "כניסה",
  "دخول",
  "đăng nhập",
  "masuk",
  "log masuk",
];
const SIGNUP_SUBMIT = [
  "sign up",
  "sign-up",
  "signup",
  "register",
  "create account",
  "create an account",
  "create my account",
  "join",
  "join now",
  "get started",
  "registrarse",
  "regístrate",
  "crear cuenta",
  "cadastrar",
  "criar conta",
  "s'inscrire",
  "inscription",
  "créer un compte",
  "registrieren",
  "konto erstellen",
  "registrati",
  "crea account",
  "registreren",
  "account aanmaken",
  "zarejestruj",
  "utwórz konto",
  "зарегистрироваться",
  "создать аккаунт",
  "kayıt ol",
  "hesap oluştur",
  "registrera",
  "skapa konto",
  "opret konto",
  "registrer",
  "rekisteröidy",
  "registrovat",
  "regisztráció",
  "înregistrare",
  "εγγραφή",
  "הרשמה",
  "đăng ký",
  "daftar",
];
const CHANGE_SUBMIT = [
  "save",
  "update",
  "change",
  "change password",
  "reset password",
  "set password",
  "apply",
  "guardar",
  "cambiar",
  "actualizar",
  "salvar",
  "alterar",
  "atualizar",
  "enregistrer",
  "modifier",
  "changer",
  "speichern",
  "ändern",
  "aktualisieren",
  "salva",
  "cambia",
  "aggiorna",
  "opslaan",
  "wijzigen",
  "zapisz",
  "zmień",
  "сохранить",
  "изменить",
  "kaydet",
  "değiştir",
  "spara",
  "ändra",
  "gem",
  "lagre",
  "endre",
  "tallenna",
  "vaihda",
  "uložit",
  "změnit",
  "mentés",
  "salvează",
  "αποθήκευση",
  "שמור",
  "حفظ",
  "lưu",
  "simpan",
  "ubah",
];
const COMMON_ANY = [
  "次へ",
  "続行",
  "続ける",
  "下一步",
  "继续",
  "繼續",
  "提交",
  "다음",
  "계속",
  "ถัดไป",
  "ดำเนินการต่อ",
];
const LOGIN_ANY = [
  "ログイン",
  "サインイン",
  "登录",
  "登入",
  "登錄",
  "로그인",
  "เข้าสู่ระบบ",
  "تسجيل الدخول",
];
const SIGNUP_ANY = ["新規登録", "アカウント作成", "注册", "註冊", "가입", "สมัคร"];
const CHANGE_ANY = ["保存", "変更", "更改", "修改", "저장", "변경", "บันทึก"];

const SUBMIT_RES: Record<
  LoginFormKind,
  { mine: RegExp; mineAny: RegExp; others: RegExp; othersAny: RegExp }
> = {
  login: {
    mine: words([...COMMON_SUBMIT, ...LOGIN_SUBMIT]),
    mineAny: anywhere([...COMMON_ANY, ...LOGIN_ANY]),
    others: words(SIGNUP_SUBMIT),
    othersAny: anywhere(SIGNUP_ANY),
  },
  username: {
    mine: words([...COMMON_SUBMIT, ...LOGIN_SUBMIT]),
    mineAny: anywhere([...COMMON_ANY, ...LOGIN_ANY]),
    others: words(SIGNUP_SUBMIT),
    othersAny: anywhere(SIGNUP_ANY),
  },
  signup: {
    mine: words([...COMMON_SUBMIT, ...SIGNUP_SUBMIT, "save", "guardar", "speichern"]),
    mineAny: anywhere([...COMMON_ANY, ...SIGNUP_ANY]),
    others: words(LOGIN_SUBMIT),
    othersAny: anywhere(LOGIN_ANY),
  },
  change: {
    mine: words([...COMMON_SUBMIT, ...CHANGE_SUBMIT]),
    mineAny: anywhere([...COMMON_ANY, ...CHANGE_ANY]),
    others: words([...LOGIN_SUBMIT, ...SIGNUP_SUBMIT]),
    othersAny: anywhere([...LOGIN_ANY, ...SIGNUP_ANY]),
  },
};

/** id / name / test-id hints for icon-only controls. */
const ATTR_SUBMIT_RE = /submit|log.?in|sign.?in|sign.?up|register|continue|next|save|update/i;
const ATTR_TOGGLE_RE = /toggle|show|hide|reveal|eye|visib|unmask|peek/i;
const ATTR_AWAY_RE = /forgot|reset|social|google|facebook|apple|github|cancel|back|close|sso/i;

/** The words a control shows or announces (text, value, aria-label, title). */
export function controlLabel(el: Element): string {
  const parts: string[] = [];
  if (el instanceof HTMLInputElement) parts.push(el.value, el.getAttribute("alt") ?? "");
  parts.push(
    el.textContent ?? "",
    el.getAttribute("aria-label") ?? "",
    el.getAttribute("title") ?? "",
  );
  const by = el.getAttribute("aria-labelledby");
  if (by) {
    const root = el.getRootNode() as Document | ShadowRoot;
    for (const id of by.split(/\s+/)) parts.push(root.getElementById?.(id)?.textContent ?? "");
  }
  return parts.join(" ").replace(/\s+/g, " ").trim().toLowerCase();
}

/** True for a button that submits its form when clicked (explicit or default `type=submit`). */
export function isSubmitButton(el: Element): boolean {
  if (el instanceof HTMLInputElement) return el.type === "submit" || el.type === "image";
  if (el instanceof HTMLButtonElement) return el.type === "submit" && !!el.form;
  return false;
}

/** An icon button that shares a small wrapper with exactly one input, a password field. */
function nearPasswordField(el: Element): boolean {
  for (let cur = composedParent(el), i = 0; cur && i < 2; cur = composedParent(cur), i++) {
    if (
      !(cur instanceof Element) ||
      cur instanceof HTMLFormElement ||
      cur === cur.ownerDocument.body
    )
      return false;
    const inputs = deepQueryAll<HTMLInputElement>(cur, "input").filter(
      (x) => x.type.toLowerCase() !== "hidden",
    );
    if (inputs.length > 1) return false;
    if (inputs[0] && isPasswordField(inputs[0])) return true;
  }
  return false;
}

/** Classifies a clicked control for a form of `kind` (see `ControlRole`). */
export function classifyControl(el: Element, kind: LoginFormKind): ControlRole {
  const label = controlLabel(el);
  const attrs = `${el.id} ${el.getAttribute("name") ?? ""} ${el.getAttribute("data-testid") ?? ""} ${el.getAttribute("class") ?? ""}`;
  if (
    el.hasAttribute("aria-pressed") ||
    (label && (TOGGLE_RE.test(label) || TOGGLE_ANY_RE.test(label)))
  )
    return "toggle";
  if (label.length > 60) return "unknown"; // a container, not a button
  const away = kind === "login" || kind === "username" ? AWAY_LOGIN_RE : AWAY_RE;
  if (label && (away.test(label) || AWAY_ANY_RE.test(label))) return "away";
  const re = SUBMIT_RES[kind];
  if (label && (re.mine.test(label) || re.mineAny.test(label))) return "submit";
  if (label && (re.others.test(label) || re.othersAny.test(label))) return "away";
  if (!label) {
    // Icon-only: a reveal toggle sits right next to the password field.
    if (ATTR_TOGGLE_RE.test(attrs)) return "toggle";
    if (ATTR_AWAY_RE.test(attrs)) return "away";
    if (ATTR_SUBMIT_RE.test(attrs)) return "submit";
    if (nearPasswordField(el)) return "toggle";
  }
  return "unknown";
}

// --------------------------------------------------------------------- cards and identities

const AC_SLOTS: Record<string, FillSlot> = {
  "cc-name": "ccName",
  "cc-number": "ccNumber",
  "cc-exp": "ccExp",
  "cc-exp-month": "ccExpMonth",
  "cc-exp-year": "ccExpYear",
  "cc-csc": "ccCsc",
  "given-name": "givenName",
  "family-name": "familyName",
  name: "fullName",
  email: "email",
  tel: "tel",
  "address-line1": "street1",
  "street-address": "street1",
  "address-line2": "street2",
  "address-level2": "city",
  "address-level1": "state",
  "postal-code": "zip",
  country: "country",
  "country-name": "country",
  bday: "bday",
};

const NAME_SLOTS: [RegExp, FillSlot][] = [
  [/card.?(holder|name)|name.?on.?card|cc.?name/i, "ccName"],
  [/card.?(number|no|num)|cc.?(number|num)|cardnumber|pan\b/i, "ccNumber"],
  [/(cvc|cvv|csc|security.?code|card.?code)/i, "ccCsc"],
  [/exp.*month|cc.?month|card.?month/i, "ccExpMonth"],
  [/exp.*year|cc.?year|card.?year/i, "ccExpYear"],
  [/expir|exp.?date|cc.?exp|mm.?yy/i, "ccExp"],
  [/first.?name|given.?name|fname|vorname/i, "givenName"],
  [/last.?name|family.?name|surname|lname|nachname/i, "familyName"],
  [/full.?name|^name$/i, "fullName"],
  [/postal|zip|post.?code|plz/i, "zip"],
  [/address.?(line)?.?2|apartment|suite|apt/i, "street2"],
  [/address.?(line)?.?1|street|address$/i, "street1"],
  [/city|town|locality/i, "city"],
  [/state|province|region|county/i, "state"],
  [/country/i, "country"],
  [/phone|mobile|tel/i, "tel"],
  [/birth|bday|dob/i, "bday"],
];

export const CARD_SLOTS = new Set<FillSlot>([
  "ccName",
  "ccNumber",
  "ccExp",
  "ccExpMonth",
  "ccExpYear",
  "ccCsc",
]);

/** The fill slot of a card / identity field, or null. Login and OTP fields are never slotted. */
export function classifyField(el: HTMLInputElement | HTMLSelectElement): FillSlot | null {
  if (el instanceof HTMLInputElement) {
    if (!isUsable(el) || isPasswordField(el)) return null;
  } else if (el.disabled) return null;
  const ac = autocompleteTokens(el);
  if (ac.includes("one-time-code")) return null;
  for (const tok of ac) {
    const s = AC_SLOTS[tok];
    if (s) return s;
  }
  if (el instanceof HTMLInputElement && isOtpField(el)) return null;
  if (ac.some((t) => t === "username" || t === "current-password")) return null;
  const tx =
    el instanceof HTMLInputElement
      ? text(el)
      : `${el.name} ${el.id} ${el.getAttribute("aria-label") ?? ""}`;
  if (el instanceof HTMLInputElement && el.type === "email") return "email";
  for (const [re, slot] of NAME_SLOTS) if (re.test(tx)) return slot;
  return null;
}

export interface SlottedField {
  el: HTMLInputElement | HTMLSelectElement;
  slot: FillSlot;
}

/** Card and identity fields in a document, in document order. */
export function detectSlottedFields(
  doc: Document,
  fields: PageFields = collectFields(doc),
): {
  cards: SlottedField[];
  identity: SlottedField[];
} {
  const cards: SlottedField[] = [];
  const identity: SlottedField[] = [];
  for (const el of fields.controls) {
    const slot = classifyField(el);
    if (!slot) continue;
    (CARD_SLOTS.has(slot) ? cards : identity).push({ el, slot });
  }
  // A lone "name" or "email" field is a newsletter box, not an identity form.
  return {
    cards: cards.some((f) => f.slot === "ccNumber") ? cards : [],
    identity: identity.length >= 3 ? identity : [],
  };
}
