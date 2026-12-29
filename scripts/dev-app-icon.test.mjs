import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";

test("the dev app icon uses the production icon's logo", () => {
  // Icon Composer ignores links, so the dev icon carries copies of these layers.
  for (const layer of ["01-mark.svg", "02-plates.svg"]) {
    const [production, dev] = ["AppIcon", "AppIconDev"].map((icon) =>
      readFileSync(new URL(`../Baros/${icon}.icon/Assets/${layer}`, import.meta.url), "utf8"),
    );
    assert.equal(dev, production, `Copy ${layer} from AppIcon.icon to AppIconDev.icon`);
  }
});
