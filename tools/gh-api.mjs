// GitHub REST を依存なしで呼ぶ最小の部品。公開 repo のログへ token を出さないため、
// 認証頭は環境変数からだけ読み、例外の文にも値を載せない。
import fs from "node:fs";

function apiUrl(env) {
  return (env.GITHUB_API_URL || "https://api.github.com").replace(/\/$/, "");
}

async function ghResponse(method, path, body, { env = process.env, fetchImpl = fetch } = {}) {
  const url = path.startsWith("https://") ? path : `${apiUrl(env)}${path}`;
  const headers = {
    accept: "application/vnd.github+json",
    "user-agent": "r2-gallery-automation",
    "x-github-api-version": "2022-11-28",
  };
  if (env.GITHUB_TOKEN) headers.authorization = `Bearer ${env.GITHUB_TOKEN}`;
  if (body !== undefined) headers["content-type"] = "application/json";

  const response = await fetchImpl(url, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  let data = null;
  if (text) {
    try {
      data = JSON.parse(text);
    } catch {
      data = text;
    }
  }
  if (!response.ok) {
    const error = new Error(`GitHub API ${method} ${path} failed: ${response.status}`);
    error.status = response.status;
    error.body = data;
    throw error;
  }
  return { data, headers: response.headers, status: response.status };
}

export async function gh(method, path, body, options = {}) {
  const response = await ghResponse(method, path, body, options);
  return response.data;
}

function nextPage(link) {
  if (!link) return null;
  for (const part of link.split(",")) {
    const match = part.match(/<([^>]+)>;\s*rel="next"/);
    if (match) return match[1];
  }
  return null;
}

export async function ghPaged(path, options = {}) {
  const items = [];
  let next = path;
  while (next) {
    const response = await ghResponse("GET", next, undefined, options);
    if (Array.isArray(response.data)) items.push(...response.data);
    next = nextPage(response.headers.get("link"));
  }
  return items;
}

export function readEvent(env = process.env) {
  return JSON.parse(fs.readFileSync(env.GITHUB_EVENT_PATH, "utf8"));
}
