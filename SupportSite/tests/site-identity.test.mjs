import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFile, readdir } from "node:fs/promises";
import { test } from "node:test";

const siteUrl = new URL("../", import.meta.url);
const distUrl = new URL("dist/", siteUrl);
const publicRoutes = ["index.html", "privacy/index.html", "support/index.html"];

async function readBuiltRoute(pathname) {
  return readFile(new URL(pathname, distUrl), "utf8");
}

async function sha256(url) {
  const contents = await readFile(url);
  return createHash("sha256").update(contents).digest("hex");
}

async function readBuiltCss() {
  const cssFiles = (await readdir(new URL("_astro/", distUrl))).filter((name) => name.endsWith(".css"));
  return (await Promise.all(cssFiles.map((name) => readFile(new URL(`_astro/${name}`, distUrl), "utf8")))).join("\n").toLowerCase();
}

test("every public route uses the production icon in its navigation and metadata", async () => {
  for (const route of publicRoutes) {
    const html = await readBuiltRoute(route);
    assert.match(html, /<link rel="icon" type="image\/png" href="\/assets\/baros-app-icon\.png">/);
    assert.match(html, /<img[^>]+src="\/assets\/baros-app-icon\.png"/);
  }
});

test("the built site uses the approved brand anchors without the superseded red palette", async () => {
  const css = await readBuiltCss();

  assert.match(css, /#1c66c7/);
  assert.match(css, /#09121d/);
  assert.match(css, /#f3ebe7/);
  assert.doesNotMatch(css, /#b4231f|#b8322d|#ff6b65/);
});

test("the homepage uses dark chrome and document pages follow the system appearance", async () => {
  const home = await readBuiltRoute("index.html");
  assert.match(home, /<meta name="color-scheme" content="dark">/);
  assert.match(home, /<meta name="theme-color" content="#080a0d" media="\(prefers-color-scheme: light\)">/);
  assert.match(home, /<meta name="theme-color" content="#080a0d" media="\(prefers-color-scheme: dark\)">/);

  for (const route of publicRoutes.filter((path) => path !== "index.html")) {
    const html = await readBuiltRoute(route);
    assert.match(html, /<meta name="color-scheme" content="light dark">/);
    assert.match(html, /<meta name="theme-color" content="#f7f5f1" media="\(prefers-color-scheme: light\)">/);
    assert.match(html, /<meta name="theme-color" content="#080a0d" media="\(prefers-color-scheme: dark\)">/);
  }

  const css = await readBuiltCss();

  assert.match(css, /@media\s*\(prefers-color-scheme:dark\)/);
  assert.match(css, /--color-page:#080a0d/);
  assert.match(css, /--color-ink:#f7f7f5/);
  assert.match(css, /--color-link:#f7f7f5/);
  assert.match(css, /--color-accent:#1768e5/);
  assert.match(css, /--color-accent-foreground:#f7f7f5/);
  assert.doesNotMatch(css, /#4d94ff/);
});

test("public imagery matches the approved production assets", async () => {
  const approvedAssets = JSON.parse(await readFile(new URL("approved-assets.json", import.meta.url), "utf8"));

  for (const [asset, approvedHash] of Object.entries(approvedAssets)) {
    // The build re-encodes the images in src/assets, so check their originals.
    const root = asset.startsWith("src/assets/") ? siteUrl : distUrl;
    assert.equal(await sha256(new URL(asset, root)), approvedHash, `${asset} does not match the approved public asset`);
  }
});
