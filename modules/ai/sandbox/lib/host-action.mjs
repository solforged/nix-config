// Local verification and strict allowlist for Bulla-attested host actions.
// Pure core: verifies domain-separated Ed25519 signatures against the pinned
// Bulla public key and maps only approved Nix build/switch actions to exact
// host commands with no arbitrary flag passthrough.

import { createPublicKey, verify } from "node:crypto";
import { resolve } from "node:path";
import { isWithin } from "./policy.mjs";

export const ACTION_SIG_PREFIX = "bulla-action-v1\n";
export const ACTION_VERSION = 1;
export const MAX_ATTESTATION_BYTES = 16 * 1024;
export const MAX_FUTURE_EXP_SEC = 300;

// RFC 8410 SubjectPublicKeyInfo header for a 32-byte raw Ed25519 public key.
const ED25519_SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex");
const SSH_ED25519_HEADER = Buffer.concat([
  Buffer.from([0, 0, 0, 11]),
  Buffer.from("ssh-ed25519", "ascii"),
  Buffer.from([0, 0, 0, 32]),
]);
const NONCE_RE = /^[A-Za-z0-9_-]{16,128}$/;

// Parses an OpenSSH authorized_keys line (`ssh-ed25519 <base64> [comment]`)
// into a Node crypto KeyObject for local Ed25519 verification.
export function parseSshEd25519PublicKey(authorizedKey) {
  const parts = String(authorizedKey || "").trim().split(/\s+/);
  if (parts.length < 2 || parts[0] !== "ssh-ed25519") {
    throw new Error("expected an ssh-ed25519 public key");
  }
  const blob = Buffer.from(parts[1], "base64");
  if (blob.length !== SSH_ED25519_HEADER.length + 32 || !blob.subarray(0, SSH_ED25519_HEADER.length).equals(SSH_ED25519_HEADER)) {
    throw new Error("invalid ssh-ed25519 key blob length or header");
  }
  const rawKey = blob.subarray(SSH_ED25519_HEADER.length);
  return createPublicKey({
    key: Buffer.concat([ED25519_SPKI_PREFIX, rawKey]),
    format: "der",
    type: "spki",
  });
}

// Cryptographically verifies a Bulla host-action attestation and checks host,
// caller, version, nonce format, and short-lived expiry.
export function verifyActionAttestation({
  publicKey,
  attestation,
  signature,
  expectedHost,
  expectedCaller,
  nowSec = Math.floor(Date.now() / 1000),
}) {
  if (!publicKey) throw new Error("host actions are not configured (missing Bulla public key)");
  if (!expectedHost || !expectedCaller) throw new Error("host action verifier missing host identity");
  if (typeof attestation !== "string" || !attestation || Buffer.byteLength(attestation) > MAX_ATTESTATION_BYTES) {
    throw new Error("invalid attestation payload");
  }
  const sigBuf = Buffer.isBuffer(signature)
    ? signature
    : typeof signature === "string"
      ? Buffer.from(signature, "base64")
      : null;
  if (!sigBuf || sigBuf.length !== 64) throw new Error("invalid ed25519 signature");

  if (!verify(null, Buffer.from(ACTION_SIG_PREFIX + attestation, "utf8"), publicKey, sigBuf)) {
    throw new Error("invalid Bulla action signature");
  }

  let parsed;
  try {
    parsed = JSON.parse(attestation);
  } catch {
    throw new Error("malformed attestation JSON");
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("malformed attestation object");
  }
  if (parsed.v !== ACTION_VERSION) throw new Error(`unsupported attestation version ${parsed.v}`);
  if (parsed.host !== expectedHost) {
    throw new Error(`attestation host ${JSON.stringify(parsed.host)} does not match ${expectedHost}`);
  }
  if (parsed.caller !== expectedCaller) {
    throw new Error(`attestation caller ${JSON.stringify(parsed.caller)} does not match ${expectedCaller}`);
  }
  if (typeof parsed.nonce !== "string" || !NONCE_RE.test(parsed.nonce)) {
    throw new Error("invalid attestation nonce");
  }
  if (!Number.isInteger(parsed.exp) || parsed.exp <= nowSec || parsed.exp > nowSec + MAX_FUTURE_EXP_SEC) {
    throw new Error("attestation is expired or has invalid expiry");
  }
  if (typeof parsed.action !== "string" || !parsed.action) throw new Error("attestation missing action");
  if (!Array.isArray(parsed.args) || !parsed.args.every((a) => typeof a === "string")) {
    throw new Error("attestation args must be a string array");
  }
  return parsed;
}

const ACTION_ALLOWLIST = {
  "nix-check": {
    flags: ["--no-build"],
    command: ({ nixBin }, args, repo) => ({ bin: nixBin, argv: ["flake", "check", ...args, repo] }),
  },
  "nix-build": {
    flags: [],
    command: ({ nhBin, nhTarget }, _args, repo) => ({ bin: nhBin, argv: [nhTarget, "build", repo] }),
  },
  "nix-switch": {
    flags: ["--dry"],
    command: ({ nhBin, nhTarget }, args, repo) => ({ bin: nhBin, argv: [nhTarget, "switch", ...args, repo] }),
  },
};

function validateRepo(rawRepo, allowedRoots, hasFlake) {
  if (typeof rawRepo !== "string" || !rawRepo.startsWith("/") || /[\0\r\n]/.test(rawRepo)) {
    throw new Error("host action requires an absolute repo path");
  }
  const normalized = resolve(rawRepo);
  if (normalized !== rawRepo.replace(/\/+$/, "") && !(rawRepo === "/" && normalized === "/")) {
    throw new Error("repo path must be normalized without traversal segments");
  }
  const roots = Array.isArray(allowedRoots) ? allowedRoots.filter(Boolean).map((r) => resolve(r)) : [];
  if (roots.length === 0 || !roots.some((root) => isWithin(normalized, root))) {
    throw new Error(`repo ${normalized} is outside this session's mounted projects`);
  }
  if (hasFlake && !hasFlake(normalized)) {
    throw new Error(`repo ${normalized} does not contain a flake.nix`);
  }
  return normalized;
}

// Strictly maps an already-verified Bulla attestation to an allowlisted Nix
// build, check, or switch invocation. Arbitrary flags and commands are denied.
export function resolveAllowlistedCommand(
  attestation,
  { platform = process.platform, allowedRoots = [], hasFlake, nhBin = "nh", nixBin = "nix" },
) {
  const repo = validateRepo(attestation.repo, allowedRoots, hasFlake);
  const spec = ACTION_ALLOWLIST[attestation.action];
  if (!spec) throw new Error(`action is not allowlisted: ${attestation.action}`);
  const args = attestation.args || [];
  if (args.length > spec.flags.length || args.some((a) => !spec.flags.includes(a)) || new Set(args).size !== args.length) {
    throw new Error(`unsupported ${attestation.action} args: ${args.join(" ")}`);
  }
  const nhTarget = platform === "darwin" ? "darwin" : "os";
  return { ...spec.command({ nhBin, nixBin, nhTarget }, args, repo), cwd: repo };
}
