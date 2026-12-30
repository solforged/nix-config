// Lets sandboxed sessions use GitHub without holding a token. Their `git` and `gh` send plain
// requests to the egress proxy (hosts/temenos sets that up); the daemon sends those on over
// TLS and signs them in, with a token that can only read unless the user allowed more.

import { execFile } from "node:child_process";
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";

const GIT_HOST = "github.com";
const SIGNED_IN_HOSTS = [GIT_HOST, "api.github.com", "uploads.github.com"];

export const isGithub = (host) => SIGNED_IN_HOSTS.includes(host.toLowerCase());

// The token for a session's level of access, or null to go without one.
export async function hostGithubToken(access) {
  if (access === "rw") {
    const { stdout } = await promisify(execFile)(process.env.TEMENOS_GH_BIN || "gh", ["auth", "token"]);
    return stdout.trim();
  }
  if (access !== "ro") return null;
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
