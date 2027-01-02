// dependabot.yml の指定が #11 の決まりから外れないことを確かめる。
// YAML パッケージを足さずに済むよう、このファイルで必要なスカラーだけを読む。
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const text = readFileSync(new URL("../.github/dependabot.yml", import.meta.url), "utf8");

function scalar(key, indent) {
  const match = text.match(new RegExp(`^ {${indent}}${key}: (.+)$`, "m"));
  return match?.[1].replaceAll('"', "");
}

describe("dependabot config", () => {
  it("covers GitHub Actions only", () => {
    expect(text).toMatch(/^version: 2$/m);
    expect(text.match(/package-ecosystem: .+/g)).toEqual(['package-ecosystem: "github-actions"']);
    expect(scalar("directory", 4)).toBe("/");
  });

  it("runs monthly at 09:00 in Japan and waits three days", () => {
    expect(scalar("interval", 6)).toBe("monthly");
    expect(scalar("time", 6)).toBe("09:00");
    expect(scalar("timezone", 6)).toBe("Asia/Tokyo");
    expect(scalar("default-days", 6)).toBe("3");
  });

  it("groups minor and patch updates and caps at two", () => {
    expect(Number(scalar("open-pull-requests-limit", 4))).toBe(2);
    expect(text).toContain("minor-patch:");
    expect(text).toContain("applies-to: version-updates");
    expect(text).toContain('update-types: ["minor", "patch"]');
  });
});
