import DefaultTheme from "vitepress/theme";
import HomePaths from "./components/HomePaths.vue";
import KeyHierarchyDiagram from "./components/KeyHierarchyDiagram.vue";
import McpFlowDiagram from "./components/McpFlowDiagram.vue";
import PairingDiagram from "./components/PairingDiagram.vue";
import SelfHostDiagram from "./components/SelfHostDiagram.vue";
import ZeroKnowledgeDiagram from "./components/ZeroKnowledgeDiagram.vue";
import "./custom.css";

const SITE_EVENT_URL = "https://lisovault.com/api/site-event";

function classifyDocsOutbound(href) {
  let u;
  try {
    u = new URL(href, window.location.href);
  } catch {
    return null;
  }
  const host = u.hostname.toLowerCase();
  if (host === "app.lisovault.com") return { kind: "start_click", platform: "web_app" };
  if (host === "apps.apple.com") return { kind: "download_click", platform: "app_store" };
  if (host === "play.google.com") return { kind: "download_click", platform: "google_play" };
  if (host === "chromewebstore.google.com") return { kind: "download_click", platform: "chrome" };
  if (host === "addons.mozilla.org") return { kind: "download_click", platform: "firefox" };
  if (host === "deploy.workers.cloudflare.com") {
    return { kind: "selfhost_click", platform: "cloudflare" };
  }
  if (host === "raw.githubusercontent.com" && /\/agent-kit\/.*skill/i.test(u.pathname)) {
    return { kind: "skill_download", platform: "agent_skill" };
  }
  if (host === "github.com" && /^\/liso-vault\//i.test(u.pathname)) {
    const path = u.pathname.toLowerCase();
    if (/^\/liso-vault\/liso\/releases/.test(path)) {
      return { kind: "download_click", platform: "github" };
    }
    if (/^\/liso-vault\/liso\/(tree|blob)\/[^/]+\/(selfhost|server\/sync)/.test(path)) {
      return { kind: "selfhost_click", platform: "github" };
    }
    // Edit-this-page links are contributors, not visitors.
    if (/^\/liso-vault\/liso\/edit\//.test(path)) return null;
    return { kind: "github_click", platform: "repo" };
  }
  return null;
}

function attachDocsOutboundBeacon() {
  if (typeof window === "undefined" || window.__lisoDocsBeaconAttached) return;
  if (window.location.hostname !== "docs.lisovault.com") return;
  window.__lisoDocsBeaconAttached = true;

  document.addEventListener(
    "click",
    (ev) => {
      if (navigator.webdriver === true || navigator.globalPrivacyControl === true) return;
      const anchor = ev.target && ev.target.closest ? ev.target.closest("a[href]") : null;
      if (!anchor) return;
      const match = classifyDocsOutbound(anchor.getAttribute("href"));
      if (!match) return;
      try {
        const payload = JSON.stringify({
          kind: match.kind,
          platform: match.platform,
          page: window.location.pathname || "/",
        });
        fetch(SITE_EVENT_URL, {
          method: "POST",
          mode: "cors",
          headers: { "Content-Type": "application/json" },
          body: payload,
          keepalive: true,
        }).catch(() => {});
      } catch {
        // never block navigation
      }
    },
    { passive: true },
  );
}

/** @type {import('vitepress').Theme} */
export default {
  extends: DefaultTheme,
  enhanceApp({ app }) {
    app.component("HomePaths", HomePaths);
    app.component("KeyHierarchyDiagram", KeyHierarchyDiagram);
    app.component("McpFlowDiagram", McpFlowDiagram);
    app.component("PairingDiagram", PairingDiagram);
    app.component("SelfHostDiagram", SelfHostDiagram);
    app.component("ZeroKnowledgeDiagram", ZeroKnowledgeDiagram);
    attachDocsOutboundBeacon();
  },
};
