// renovate.json の指定が #11 の決まりから外れないことを確かめる。
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const config = JSON.parse(readFileSync(new URL("../renovate.json", import.meta.url), "utf8"));

function rule(packageName) {
  const found = config.packageRules.find((r) => r.matchPackageNames?.includes(packageName));
  expect(found, `${packageName} の規則が renovate.json に無い`).toBeDefined();
  return found;
}

describe("renovate config", () => {
  it("covers npm, and Flutter pub only", () => {
    expect(config.enabledManagers).toEqual(["npm", "pub"]);
  });

  it("runs monthly before 09:00 in Japan and waits three days", () => {
    expect(config.timezone).toBe("Asia/Tokyo");
    expect(config.schedule).toEqual(["before 9am on the first day of the month"]);
    expect(config.minimumReleaseAge).toBe("3 days");
  });

  it("caps open PRs at four across npm and pub", () => {
    // 旧 Dependabot は ecosystem ごとに2本まで。Renovate は npm と pub を合わせて数えるので4本に固定する。
    expect(config.prConcurrentLimit).toBe(4);
  });

  it("keeps release notes out of PR bodies", () => {
    // リリースノートの語で PR 本文の検査が赤になるのを防ぐ。
    expect(config.fetchChangeLogs).toBe("off");
  });

  it("groups minor and patch updates into one PR", () => {
    const group = config.packageRules.find((r) => r.groupName === "minor-patch");
    expect(group, "minor-patch の group の規則が renovate.json に無い").toBeDefined();
    expect(group.matchUpdateTypes).toEqual(["minor", "patch"]);
  });

  it("raises pub lower bounds for in-range releases except the Dart SDK", () => {
    // Renovate は後ろの規則が勝つので、dart の除外は bump の規則より後ろに要る。
    const pub = config.packageRules.filter((r) => r.matchManagers?.includes("pub"));
    expect(pub.map((r) => [r.matchDepNames, r.rangeStrategy])).toEqual([
      [undefined, "bump"],
      [["dart"], "replace"],
    ]);
  });

  it("leaves the vendored native plugins alone", () => {
    const found = config.packageRules.find((r) => r.matchFileNames?.includes("native_plugins/**"));
    expect(found?.enabled).toBe(false);
  });

  it("does not propose versions that need a newer test or Flutter toolchain", () => {
    expect(rule("@cloudflare/vitest-pool-workers").allowedVersions).toBe("<0.13.0");
    expect(rule("cached_network_image").allowedVersions).toBe("<4.0.4");
    expect(rule("path_provider").allowedVersions).toBe("<2.1.7");
    expect(rule("image").allowedVersions).toBe("<4.14.0");
  });
});
