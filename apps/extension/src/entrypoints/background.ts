// SPDX-License-Identifier: AGPL-3.0-only
import { defineBackground } from "wxt/utils/define-background";
import { startBackground } from "../background/index.ts";

export default defineBackground(() => {
  startBackground({
    firefox: import.meta.env.FIREFOX === true,
    safari: import.meta.env.SAFARI === true,
  });
});
