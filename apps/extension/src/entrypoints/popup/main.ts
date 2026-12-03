// SPDX-License-Identifier: AGPL-3.0-only
import "../../ui/theme.css";
import "./style.css";
import { startPopup } from "../../ui/popup.ts";

void startPopup(document.getElementById("app") as HTMLElement);
