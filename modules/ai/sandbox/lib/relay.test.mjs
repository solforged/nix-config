import assert from "node:assert/strict";
import test from "node:test";
import { openPath } from "./relay.mjs";

test("the model gateway answers only requests that know the session's secret", () => {
  assert.equal(openPath("POST /s3cret/v1/chat HTTP/1.1\r\nHost: x\r\n\r\nbody", "s3cret"), "POST /v1/chat HTTP/1.1\r\nHost: x\r\n\r\nbody");
  for (const line of ["POST /v1/chat HTTP/1.1", "GET /s3cret2/v1 HTTP/1.1", "GET http://x/s3cret/v1 HTTP/1.1", "GET /", ""]) {
    assert.equal(openPath(line, "s3cret"), null);
  }
});
