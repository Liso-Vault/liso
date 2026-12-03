// SPDX-License-Identifier: AGPL-3.0-only
import "../../ui/theme.css";
import "../options/style.css";
import { startPasskeyPage } from "../../ui/passkey-page.ts";

void startPasskeyPage(document.getElementById("app") as HTMLElement);
