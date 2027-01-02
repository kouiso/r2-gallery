// dependabot.yml の指定が #11 の決まりから外れないことを確かめる。
// YAML パッケージを足さずに済むよう、このファイルで必要なスカラーだけを読む。
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const text = readFileSync(new URL("../.github/dependabot.yml", import.meta.url), "utf8");

function updateSections() {
  const lines = text.split("\n");
  const starts = lines
    .map((line, index) => [line, index])
    .filter(([line]) => line.startsWith('  - package-ecosystem: "'))
    .map(([, index]) => index);
  return starts.map((start, index) => lines.slice(start, starts[index + 1]).join("\n"));
}

function scalar(section, key, indent) {
  const match = section.match(new RegExp(`^ {${indent}}${key}: (.+)$`, "m"));
  return match?.[1].replaceAll('"', "");
}

describe("dependabot config", () => {
  it("uses version 2 and covers npm, Flutter pub, and GitHub Actions", () => {
    expect(text).toMatch(/^version: 2$/m);
    const sections = updateSections();
    expect(sections).toHaveLength(3);
    expect(sections[0]).toMatch(/^ {2}- package-ecosystem: "npm"/);
    expect(scalar(sections[0], "directory", 4)).toBe("/");
    expect(sections[1]).toMatch(/^ {2}- package-ecosystem: "pub"/);
    expect(scalar(sections[1], "directory", 4)).toBe("/flutter");
    expect(sections[2]).toMatch(/^ {2}- package-ecosystem: "github-actions"/);
    expect(scalar(sections[2], "directory", 4)).toBe("/");
  });

  it("runs monthly at 09:00 in Japan and waits three days", () => {
    for (const section of updateSections()) {
      expect(scalar(section, "interval", 6)).toBe("monthly");
      expect(scalar(section, "time", 6)).toBe("09:00");
      expect(scalar(section, "timezone", 6)).toBe("Asia/Tokyo");
      expect(scalar(section, "default-days", 6)).toBe("3");
    }
  });

  it("groups minor and patch updates and caps each ecosystem at two", () => {
    for (const section of updateSections()) {
      expect(Number(scalar(section, "open-pull-requests-limit", 4))).toBe(2);
      expect(section).toContain("minor-patch:");
      expect(section).toContain("applies-to: version-updates");
      expect(section).toContain('update-types: ["minor", "patch"]');
    }
  });

  it("does not propose versions that need a newer test or Flutter toolchain", () => {
    const [npm, pub] = updateSections();
    expect(npm).toContain('dependency-name: "@cloudflare/vitest-pool-workers"');
    expect(npm).toContain('versions: [">= 0.13.0"]');
    expect(pub).toContain('dependency-name: "cached_network_image"');
    expect(pub).toContain('versions: [">= 4.0.4"]');
    expect(pub).toContain('dependency-name: "path_provider"');
    expect(pub).toContain('versions: [">= 2.1.7"]');
  });
});
