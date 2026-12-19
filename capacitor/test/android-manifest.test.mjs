import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const manifest = read("../android/app/src/main/AndroidManifest.xml");
const settingsGradle = read("../android/settings.gradle");
const appBuildGradle = read("../android/app/build.gradle");
const playerPlugin = read(
  "../android/app/src/main/java/app/r2gallery/plugins/R2PlayerPlugin.kt",
);
const eslintConfig = read("../../eslint.config.js");

test("network video playback declares INTERNET permission", () => {
  assert.match(
    manifest,
    /<uses-permission android:name="android\.permission\.INTERNET" \/>/,
  );
});

test("android build applies the generated Capacitor plugin wiring", () => {
  assert.match(settingsGradle, /apply from: 'capacitor\.settings\.gradle'/);
  assert.match(appBuildGradle, /apply from: 'capacitor\.build\.gradle'/);
});

test("native player is released when the activity is destroyed", () => {
  assert.match(playerPlugin, /override fun handleOnDestroy\(\)/);
  assert.match(playerPlugin, /player\?\.release\(\)/);
});

test("root lint ignores generated android build output", () => {
  assert.match(eslintConfig, /capacitor\/android\/\*\*\/build/);
});
