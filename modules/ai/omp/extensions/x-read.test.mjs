import assert from "node:assert/strict";
import test from "node:test";
import { xStatusToFx } from "./x-read.ts";

test("rewrites X and Twitter status links to the fxtwitter API", () => {
  assert.equal(
    xStatusToFx("https://x.com/jamesmanuell/status/2137948006452175128?s=19"),
    "https://api.fxtwitter.com/jamesmanuell/status/2137948006452175128",
  );
  assert.equal(
    xStatusToFx("https://www.twitter.com/jack/status/20"),
    "https://api.fxtwitter.com/jack/status/20",
  );
  assert.equal(
    xStatusToFx("https://mobile.x.com/jack/status/20"),
    "https://api.fxtwitter.com/jack/status/20",
  );
  assert.equal(
    xStatusToFx("https://fixupx.com/jack/status/20"),
    "https://api.fxtwitter.com/jack/status/20",
  );
});

test("handles /i/web/ status links and keeps line selectors", () => {
  assert.equal(
    xStatusToFx("https://x.com/i/web/status/20"),
    "https://api.fxtwitter.com/i/status/20",
  );
  assert.equal(
    xStatusToFx("https://x.com/jack/status/20:1-20"),
    "https://api.fxtwitter.com/jack/status/20:1-20",
  );
});

test("ignores non-status and unrelated URLs", () => {
  assert.equal(xStatusToFx("https://x.com/jack"), null);
  assert.equal(xStatusToFx("https://x.com/jack/status/abc"), null);
  assert.equal(xStatusToFx("https://example.com/jack/status/20"), null);
  assert.equal(xStatusToFx("https://api.fxtwitter.com/jack/status/20"), null);
});
