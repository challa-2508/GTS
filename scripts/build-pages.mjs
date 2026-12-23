import { cp, mkdir, rm, writeFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { resolve } from "node:path";

const projectRoot = fileURLToPath(new URL("../", import.meta.url));
const outputDirectory = resolve(projectRoot, "_site");

const publicFiles = [
  "index.html",
  "about.html",
  "sourcing-solutions.html",
  "product-categories.html",
  "procurement-support.html",
  "tenders.html",
  "contact.html",
  "auth-callback.html",
  "staff-login.html",
  "staff-dashboard.html",
  "styles.css",
  "script.js",
  "staff-auth.css",
  "staff-auth.js",
  "staff-dashboard.css",
  "staff-dashboard.js",
  "staff-dashboard-logic.mjs",
  "backend-config.js",
  "robots.txt",
  "sitemap.xml",
  "favicon.svg",
  "favicon.ico",
  "favicon-16x16.png",
  "favicon-32x32.png",
  "apple-touch-icon.png",
];

await rm(outputDirectory, { recursive: true, force: true });
await mkdir(outputDirectory, { recursive: true });

for (const file of publicFiles) {
  await cp(resolve(projectRoot, file), resolve(outputDirectory, file));
}

for (const directory of ["images", "assets"]) {
  await cp(
    resolve(projectRoot, directory),
    resolve(outputDirectory, directory),
    { recursive: true },
  );
}

await writeFile(resolve(outputDirectory, ".nojekyll"), "");
