import { existsSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { spawnSync } from "node:child_process";

const root = fileURLToPath(new URL("..", import.meta.url));
const pocRoot = join(root, "poc");
const scripts = readdirSync(pocRoot, { withFileTypes: true })
  .filter((entry) => entry.isDirectory())
  .map((entry) => join(pocRoot, entry.name, "run-jvm-tests.sh"))
  .filter((script) => existsSync(script))
  .sort();

if (scripts.length === 0) {
  throw new Error("capacitor/poc に run-jvm-tests.sh がありません");
}

for (const script of scripts) {
  console.log(`RUN ${script}`);
  const result = spawnSync("sh", [script], { stdio: "inherit" });
  if (result.status !== 0) process.exit(result.status ?? 1);
}
