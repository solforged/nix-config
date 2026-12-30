import assert from "node:assert/strict";
import { generateKeyPairSync, sign } from "node:crypto";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { parseHostActionCli } from "../guest/host-action.mjs";
import {
  ACTION_SIG_PREFIX,
  parseSshEd25519PublicKey,
  resolveAllowlistedCommand,
  verifyActionAttestation,
} from "./host-action.mjs";

function makeEd25519Pair() {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  // Extract the 32-byte raw public key from SPKI DER (44 bytes total).
  const spki = publicKey.export({ format: "der", type: "spki" });
  const rawPub = spki.subarray(spki.length - 32);
  const type = Buffer.from("ssh-ed25519", "ascii");
  const wire = Buffer.alloc(4 + type.length + 4 + rawPub.length);
  wire.writeUInt32BE(type.length, 0);
  type.copy(wire, 4);
  wire.writeUInt32BE(rawPub.length, 4 + type.length);
  rawPub.copy(wire, 4 + type.length + 4);
  return {
    authorizedKey: `ssh-ed25519 ${wire.toString("base64")} test-bulla-auth`,
    privateKey,
  };
}

function signAttestation(privateKey, obj) {
  const attestation = JSON.stringify(obj);
  const sig = sign(null, Buffer.from(ACTION_SIG_PREFIX + attestation, "utf8"), privateKey);
  return { attestation, signature: sig.toString("base64") };
}

test("parseSshEd25519PublicKey parses valid OpenSSH ed25519 keys and rejects malformed input", () => {
  const { authorizedKey } = makeEd25519Pair();
  const key = parseSshEd25519PublicKey(authorizedKey);
  assert.equal(key.asymmetricKeyType, "ed25519");

  // Real pinned bullaAuthKey format parses cleanly too.
  const pinned = parseSshEd25519PublicKey(
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK9XC61FKd7HWPKmj72+gngCQtfanSZaCqnAtL3Ji/jv bulla-auth",
  );
  assert.equal(pinned.asymmetricKeyType, "ed25519");

  assert.throws(() => parseSshEd25519PublicKey("ssh-rsa AAAA"), /expected an ssh-ed25519/);
  assert.throws(() => parseSshEd25519PublicKey("ssh-ed25519 AAAA"), /invalid ssh-ed25519 key blob length/);
});

test("verifyActionAttestation enforces signature, domain separation, host, caller, nonce, and expiry", () => {
  const { authorizedKey, privateKey } = makeEd25519Pair();
  const other = makeEd25519Pair();
  const publicKey = parseSshEd25519PublicKey(authorizedKey);
  const nowSec = 1_800_000_000;

  const base = {
    v: 1,
    host: "hyperion",
    caller: "temenos@hyperion",
    action: "nix-switch",
    args: ["--dry"],
    repo: "/Users/admin/src/nix-config",
    nonce: "nonce-1234567890abcdef",
    exp: nowSec + 120,
  };

  const valid = signAttestation(privateKey, base);
  const verified = verifyActionAttestation({
    publicKey,
    ...valid,
    expectedHost: "hyperion",
    expectedCaller: "temenos@hyperion",
    nowSec,
  });
  assert.equal(verified.action, "nix-switch");
  assert.deepEqual(verified.args, ["--dry"]);

  // Wrong signing key, tampered payload, or missing domain prefix must fail.
  const wrongKey = signAttestation(other.privateKey, base);
  assert.throws(
    () =>
      verifyActionAttestation({
        publicKey,
        ...wrongKey,
        expectedHost: "hyperion",
        expectedCaller: "temenos@hyperion",
        nowSec,
      }),
    /invalid Bulla action signature/,
  );

  const rawSigWithoutPrefix = sign(null, Buffer.from(valid.attestation, "utf8"), privateKey).toString("base64");
  assert.throws(
    () =>
      verifyActionAttestation({
        publicKey,
        attestation: valid.attestation,
        signature: rawSigWithoutPrefix,
        expectedHost: "hyperion",
        expectedCaller: "temenos@hyperion",
        nowSec,
      }),
    /invalid Bulla action signature/,
  );

  // Wrong host, wrong caller, expired, or overly distant expiry fail closed.
  for (const [name, overrides, pattern] of [
    ["wrong host", { host: "amarna", caller: "temenos@amarna" }, /does not match hyperion/],
    ["non-sandbox caller", { caller: "hyperion" }, /does not match temenos@hyperion/],
    ["expired", { exp: nowSec - 1 }, /expired/],
    ["too far future", { exp: nowSec + 3600 }, /invalid expiry/],
    ["short nonce", { nonce: "abc" }, /invalid attestation nonce/],
    ["wrong version", { v: 2 }, /unsupported attestation version/],
  ]) {
    const signed = signAttestation(privateKey, { ...base, ...overrides });
    assert.throws(
      () =>
        verifyActionAttestation({
          publicKey,
          ...signed,
          expectedHost: "hyperion",
          expectedCaller: "temenos@hyperion",
          nowSec,
        }),
      pattern,
      name,
    );
  }
});

test("resolveAllowlistedCommand maps only narrow Nix actions within session roots", () => {
  const opts = {
    platform: "darwin",
    allowedRoots: ["/Users/admin/src/nix-config"],
    hasFlake: (dir) => dir === "/Users/admin/src/nix-config",
    nhBin: "/nix/store/nh",
    nixBin: "/nix/store/nix",
  };

  assert.deepEqual(
    resolveAllowlistedCommand(
      { action: "nix-check", args: [], repo: "/Users/admin/src/nix-config" },
      opts,
    ),
    { bin: "/nix/store/nix", argv: ["flake", "check", "/Users/admin/src/nix-config"], cwd: "/Users/admin/src/nix-config" },
  );
  assert.deepEqual(
    resolveAllowlistedCommand(
      { action: "nix-check", args: ["--no-build"], repo: "/Users/admin/src/nix-config" },
      opts,
    ),
    {
      bin: "/nix/store/nix",
      argv: ["flake", "check", "--no-build", "/Users/admin/src/nix-config"],
      cwd: "/Users/admin/src/nix-config",
    },
  );
  assert.deepEqual(
    resolveAllowlistedCommand(
      { action: "nix-build", args: [], repo: "/Users/admin/src/nix-config" },
      opts,
    ),
    { bin: "/nix/store/nh", argv: ["darwin", "build", "/Users/admin/src/nix-config"], cwd: "/Users/admin/src/nix-config" },
  );
  assert.deepEqual(
    resolveAllowlistedCommand(
      { action: "nix-switch", args: ["--dry"], repo: "/Users/admin/src/nix-config" },
      { ...opts, platform: "linux" },
    ),
    { bin: "/nix/store/nh", argv: ["os", "switch", "--dry", "/Users/admin/src/nix-config"], cwd: "/Users/admin/src/nix-config" },
  );

  // Rejects arbitrary flags, non-allowlisted actions, path traversal, and outside repos.
  assert.throws(
    () =>
      resolveAllowlistedCommand(
        { action: "nix-check", args: ["--option", "post-build-hook", "/tmp/evil"], repo: "/Users/admin/src/nix-config" },
        opts,
      ),
    /unsupported nix-check args/,
  );
  assert.throws(
    () =>
      resolveAllowlistedCommand(
        { action: "nix-switch", args: ["--", "--impure"], repo: "/Users/admin/src/nix-config" },
        opts,
      ),
    /unsupported nix-switch args/,
  );
  assert.throws(
    () =>
      resolveAllowlistedCommand(
        { action: "ovnfs", args: ["land"], repo: "/Users/admin/src/nix-config" },
        opts,
      ),
    /not allowlisted/,
  );
  assert.throws(
    () =>
      resolveAllowlistedCommand(
        { action: "nix-build", args: [], repo: "/Users/admin/src/other-repo" },
        opts,
      ),
    /outside this session's mounted projects/,
  );
  assert.throws(
    () =>
      resolveAllowlistedCommand(
        { action: "nix-build", args: [], repo: "/Users/admin/src/nix-config/../other" },
        opts,
      ),
    /without traversal segments/,
  );
});

test("parseHostActionCli finds parent flake.nix and rejects unknown flags", () => {
  const dir = mkdtempSync(join(tmpdir(), "tmns-cli-act-"));
  const sub = join(dir, "modules", "ai");
  mkdirSync(sub, { recursive: true });
  writeFileSync(join(dir, "flake.nix"), "{}\n");
  try {
    assert.deepEqual(parseHostActionCli(["nix-check", "--no-build", "--summary", "check edits"], sub), {
      help: false,
      action: "nix-check",
      args: ["--no-build"],
      repo: dir,
      summary: "check edits",
    });
    assert.deepEqual(parseHostActionCli(["nix-switch", "--dry"], dir), {
      help: false,
      action: "nix-switch",
      args: ["--dry"],
      repo: dir,
      summary: "",
    });
    assert.throws(() => parseHostActionCli(["nix-build", "--impure"], dir), /unsupported option/);
    assert.throws(() => parseHostActionCli(["ovnfs"], dir), /unsupported action/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
