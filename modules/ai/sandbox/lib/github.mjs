// Lets sandboxed sessions use GitHub without holding a token. Their `git` and `gh` send plain
// requests to the egress proxy (hosts/temenos sets that up); the daemon sends those on over
// TLS and signs them in, with a token scoped to the session's repository by default unless
// the user allowed broader access (`ro:all` or `rw`).

import { execFile } from "node:child_process";
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join, posix } from "node:path";
import { promisify } from "node:util";

const GIT_HOST = "github.com";
const API_HOST = "api.github.com";
const UPLOADS_HOST = "uploads.github.com";
const SIGNED_IN_HOSTS = [GIT_HOST, API_HOST, UPLOADS_HOST];

const PRIVATE_WEB_PREFIXES = ["/settings", "/notifications", "/sessions", "/account"];
const SAFE_IDENTITY_PATHS = new Set(["/user", "/meta", "/rate_limit", "/octocat", "/zen"]);
const PRIVATE_ACCOUNT_PREFIXES = ["/user/", "/notifications", "/gists", "/installation"];

// Fields in GraphQL that can enumerate or read arbitrary private repositories outside
// an explicitly scoped `repository(owner: ..., name: ...)` call. Note that `node {` and
// `nodes {` (without parentheses) are standard GraphQL connection fields inside a repo.
const CROSS_REPO_GRAPHQL_RE =
  /(?:\b(?:nodes?|search|organizations?|repositoryOwner|enterprise)\s*\(|\b(?:repositories|repositoriesContributedTo|gists|starredRepositories|watching|projectsV2)\b)/i;

export const isGithub = (host) => SIGNED_IN_HOSTS.includes(host.toLowerCase());

export function normalizeRepoSlug(owner, repo) {
  if (!owner || !repo) return null;
  const cleanOwner = owner.trim().toLowerCase();
  const cleanRepo = repo.trim().toLowerCase().replace(/\.git$/, "");
  if (!/^[a-z0-9][a-z0-9._-]*$/.test(cleanOwner) || !/^[a-z0-9][a-z0-9._-]*$/.test(cleanRepo)) {
    return null;
  }
  return `${cleanOwner}/${cleanRepo}`;
}

// Extracts `owner/repo` from a GitHub HTTPS, HTTP, or SSH remote URL, or null.
export function parseGithubRepoUrl(rawUrl) {
  const text = String(rawUrl || "").trim();
  const scp = /^git@github\.com:([^/]+)\/([^/?#]+?)(?:\.git)?\/?$/i.exec(text);
  if (scp) return normalizeRepoSlug(scp[1], scp[2]);
  try {
    const u = new URL(text);
    if (u.hostname.toLowerCase() !== GIT_HOST) return null;
    const [owner, repo] = u.pathname.split("/").filter(Boolean);
    return normalizeRepoSlug(owner, repo);
  } catch {
    return null;
  }
}

function normalizePathname(rawPathname) {
  try {
    const decoded = decodeURIComponent(rawPathname || "/");
    if (decoded.includes("\0") || decoded.includes("\\")) return null;
    return posix.normalize(decoded.startsWith("/") ? decoded : `/${decoded}`);
  } catch {
    return null;
  }
}

function resolveGraphqlArg(expr, variables) {
  const trimmed = expr.trim();
  if (trimmed.startsWith('"')) {
    try {
      const val = JSON.parse(trimmed);
      return typeof val === "string" ? val : null;
    } catch {
      return null;
    }
  }
  if (trimmed.startsWith("$")) {
    const val = variables?.[trimmed.slice(1)];
    return typeof val === "string" ? val : null;
  }
  return null;
}

// Classifies a GraphQL request body into scoped repo targets, a pure `viewer { login }`
// identity check, or `global` (cross-repo / unparsable).
export function classifyGithubGraphql(bodyText) {
  let parsed;
  try {
    parsed = JSON.parse(bodyText || "");
  } catch {
    return { kind: "global", reason: "unparsable GraphQL body" };
  }
  if (typeof parsed?.query !== "string") return { kind: "global", reason: "missing GraphQL query" };
  const variables = parsed.variables && typeof parsed.variables === "object" ? parsed.variables : {};
  // Strip `#` comments outside string literals, then redact string literals for field checks.
  const query = parsed.query.replace(/"(?:\\.|[^"\\])*"|#[^\n]*/g, (m) => (m[0] === "#" ? "" : m));
  const withoutStrings = query.replace(/"(?:\\.|[^"\\])*"/g, '""');
  if (CROSS_REPO_GRAPHQL_RE.test(withoutStrings)) {
    return { kind: "global", reason: "cross-repo GraphQL field" };
  }
  // Reject arbitrary viewer fields except simple `viewer { login }` (used by `gh` auth checks).
  const allViewers = [...withoutStrings.matchAll(/\bviewer\b/g)];
  const viewerCalls = [...withoutStrings.matchAll(/\bviewer\s*\{([^}]*)\}/g)];
  if (
    allViewers.length !== viewerCalls.length ||
    viewerCalls.some((m) => {
      const fields = m[1].trim().split(/\s+/).filter(Boolean);
      return fields.length === 0 || !fields.every((f) => f === "login" || f === "__typename");
    })
  ) {
    return { kind: "global", reason: "broad viewer GraphQL query" };
  }

  const repoMatches = [...query.matchAll(/\brepository\s*\(([^)]*)\)/g)];
  if (repoMatches.length === 0) {
    return viewerCalls.length > 0 && !/\bmutation\b/i.test(withoutStrings)
      ? { kind: "identity" }
      : { kind: "global", reason: "unscoped GraphQL query" };
  }

  const repos = [];
  for (const [, args] of repoMatches) {
    const ownerMatch = /\bowner\s*:\s*(\$[A-Za-z_][A-Za-z0-9_]*|"(?:\\.|[^"\\])*")/.exec(args);
    const nameMatch = /\bname\s*:\s*(\$[A-Za-z_][A-Za-z0-9_]*|"(?:\\.|[^"\\])*")/.exec(args);
    const slug = normalizeRepoSlug(
      ownerMatch && resolveGraphqlArg(ownerMatch[1], variables),
      nameMatch && resolveGraphqlArg(nameMatch[1], variables),
    );
    if (!slug) return { kind: "global", reason: "unresolved GraphQL repository arguments" };
    if (!repos.includes(slug)) repos.push(slug);
  }
  return { kind: "repos", repos };
}

// Classifies a GitHub HTTP request to decide whether a repo-scoped `ro` token applies.
export function githubRequestScope(host, method, rawPathname, bodyText = "") {
  const h = String(host || "").toLowerCase();
  const pathname = normalizePathname(rawPathname);
  if (!pathname) return { kind: "global", privateEndpoint: true, reason: "malformed path" };
  const segs = pathname.split("/").filter(Boolean);

  if (h === GIT_HOST) {
    if (PRIVATE_WEB_PREFIXES.some((p) => pathname === p || pathname.startsWith(`${p}/`))) {
      return { kind: "global", privateEndpoint: true };
    }
    const repo = segs.length >= 2 ? normalizeRepoSlug(segs[0], segs[1]) : null;
    return repo ? { kind: "repo", repo } : { kind: "global", privateEndpoint: false };
  }

  if (h === API_HOST || h === UPLOADS_HOST) {
    if (segs[0]?.toLowerCase() === "repos" && segs.length >= 3) {
      const repo = normalizeRepoSlug(segs[1], segs[2]);
      if (repo) return { kind: "repo", repo };
    }
    if (h === API_HOST && pathname === "/graphql") {
      return { ...classifyGithubGraphql(bodyText), privateEndpoint: true };
    }
    if (h === API_HOST && (method === "GET" || method === "HEAD") && SAFE_IDENTITY_PATHS.has(pathname)) {
      return { kind: "identity" };
    }
    const privateEndpoint = PRIVATE_ACCOUNT_PREFIXES.some(
      (p) => pathname === p.replace(/\/$/, "") || pathname.startsWith(p),
    );
    return { kind: "global", privateEndpoint };
  }

  return { kind: "global", privateEndpoint: false };
}

// Decides whether to inject a host GitHub token, block the request, or alert on 401/403/404
// for a session's configured access mode and repository list.
export function evaluateGithubAccess(access, sessionRepos, scope) {
  if (access === "off") return { inject: false, block: false };
  if (access === "rw") return { inject: true, tokenAccess: "rw", block: false };
  if (access === "ro:all") return { inject: true, tokenAccess: "ro", block: false };
  if (access !== "ro") return { inject: false, block: false };

  const allowed = new Set((sessionRepos || []).map((r) => r.toLowerCase()));
  // If the session has no detected GitHub repo (e.g. a non-GitHub or scratch folder),
  // stay strict: never silently inject private-repo credentials into arbitrary repos.
  if (scope.kind === "identity") {
    return { inject: true, tokenAccess: "ro", block: false };
  }
  if (scope.kind === "repo") {
    if (allowed.has(scope.repo)) {
      return { inject: true, tokenAccess: "ro", block: false };
    }
    // Forward unauthenticated so public repositories work seamlessly; alert if GitHub
    // denies access (indicating a private repository outside this session's scope).
    return { inject: false, block: false, alertOnUnauthorized: scope.repo };
  }
  if (scope.kind === "repos") {
    const outside = scope.repos.filter((r) => !allowed.has(r));
    if (scope.repos.length > 0 && outside.length === 0) {
      return { inject: true, tokenAccess: "ro", block: false };
    }
    return {
      inject: false,
      block: true,
      target: outside.join(", ") || "other repositories",
      reason: `GitHub access is scoped to ${allowed.size > 0 ? [...allowed].join(", ") : "no repositories"}`,
    };
  }
  if (scope.privateEndpoint) {
    return {
      inject: false,
      block: true,
      target: scope.reason || "account-wide GitHub API",
      reason: `GitHub access is scoped to ${allowed.size > 0 ? [...allowed].join(", ") : "this repository"}`,
    };
  }
  return { inject: false, block: false, alertOnUnauthorized: "other GitHub resource" };
}

// The token for a session's level of access, or null to go without one.
export async function hostGithubToken(access) {
  if (access === "rw") {
    const { stdout } = await promisify(execFile)(process.env.TEMENOS_GH_BIN || "gh", ["auth", "token"]);
    return stdout.trim();
  }
  if (access !== "ro" && access !== "ro:all") return null;
  try {
    return (await readFile(join(homedir(), ".config", "git", "github-readonly-token"), "utf8")).trim();
  } catch (err) {
    if (err.code === "ENOENT") return null; // Public repositories still work.
    throw err;
  }
}

export function githubAuthorization(host, token) {
  if (host.toLowerCase() !== GIT_HOST) return `Authorization: Bearer ${token}`;
  return `Authorization: Basic ${Buffer.from(`x-access-token:${token}`).toString("base64")}`;
}
