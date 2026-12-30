import assert from "node:assert/strict";
import test from "node:test";
import {
  classifyGithubGraphql,
  evaluateGithubAccess,
  githubRequestScope,
  parseGithubRepoUrl,
} from "./github.mjs";

test("parses GitHub repository slugs from HTTPS, HTTP, and SSH remote URLs", () => {
  for (const [url, expected] of [
    ["https://github.com/Solforged/nix-config.git", "solforged/nix-config"],
    ["https://github.com/solforged/nix-config", "solforged/nix-config"],
    ["http://github.com/solforged/bulla.git", "solforged/bulla"],
    ["git@github.com:solforged/pinax.git", "solforged/pinax"],
    ["ssh://git@github.com/solforged/nota.git", "solforged/nota"],
    ["ssh://git@github.com:22/solforged/glossa", "solforged/glossa"],
    ["https://gitlab.com/solforged/pinax.git", null],
    ["not a url", null],
  ]) {
    assert.equal(parseGithubRepoUrl(url), expected, url);
  }
});

test("repo-scoped ro injects tokens only for mounted repos and safe identity endpoints", () => {
  const repos = ["solforged/nix-config"];

  // Current repo git and REST calls get the host token.
  assert.deepEqual(
    evaluateGithubAccess("ro", repos, githubRequestScope("github.com", "GET", "/solforged/nix-config.git/info/refs")),
    { inject: true, tokenAccess: "ro", block: false },
  );
  assert.deepEqual(
    evaluateGithubAccess("ro", repos, githubRequestScope("api.github.com", "GET", "/repos/solforged/nix-config/pulls")),
    { inject: true, tokenAccess: "ro", block: false },
  );
  assert.deepEqual(
    evaluateGithubAccess("ro", repos, githubRequestScope("api.github.com", "GET", "/user")),
    { inject: true, tokenAccess: "ro", block: false },
  );

  // Other repos forward unauthenticated (so public OSS works) and alert on 401/403/404.
  assert.deepEqual(
    evaluateGithubAccess("ro", repos, githubRequestScope("github.com", "GET", "/nixos/nixpkgs.git/info/refs")),
    { inject: false, block: false, alertOnUnauthorized: "nixos/nixpkgs" },
  );
  assert.deepEqual(
    evaluateGithubAccess("ro", repos, githubRequestScope("api.github.com", "GET", "/repos/solforged/secret/contents/x")),
    { inject: false, block: false, alertOnUnauthorized: "solforged/secret" },
  );

  // Account-wide private APIs are blocked directly under scoped ro.
  for (const path of ["/user/repos", "/notifications", "/gists"]) {
    const res = evaluateGithubAccess("ro", repos, githubRequestScope("api.github.com", "GET", path));
    assert.equal(res.block, true, path);
    assert.equal(res.inject, false, path);
  }

  // ro:all and rw keep unscoped token injection.
  assert.deepEqual(
    evaluateGithubAccess("ro:all", repos, githubRequestScope("api.github.com", "GET", "/user/repos")),
    { inject: true, tokenAccess: "ro", block: false },
  );
  assert.deepEqual(
    evaluateGithubAccess("rw", repos, githubRequestScope("api.github.com", "POST", "/repos/solforged/other/issues")),
    { inject: true, tokenAccess: "rw", block: false },
  );
});

test("GraphQL inspection allows scoped gh queries and blocks cross-repo reads", () => {
  const repos = ["solforged/nix-config"];

  // Typical `gh pr list` query using connection `nodes { ... }` and variables.
  const ghPrList = JSON.stringify({
    query: `query PullRequestList($owner: String!, $repo: String!) {
      repository(owner: $owner, name: $repo) {
        pullRequests(first: 30) { nodes { number title } edges { node { id } } }
      }
    }`,
    variables: { owner: "solforged", repo: "nix-config" },
  });
  assert.deepEqual(classifyGithubGraphql(ghPrList), { kind: "repos", repos: ["solforged/nix-config"] });
  assert.equal(
    evaluateGithubAccess("ro", repos, githubRequestScope("api.github.com", "POST", "/graphql", ghPrList)).inject,
    true,
  );

  // Pure viewer login check used by `gh`.
  const viewerLogin = JSON.stringify({ query: "query { viewer { login } }" });
  assert.deepEqual(classifyGithubGraphql(viewerLogin), { kind: "identity" });
  assert.equal(
    evaluateGithubAccess("ro", repos, githubRequestScope("api.github.com", "POST", "/graphql", viewerLogin)).inject,
    true,
  );

  // Cross-repo literal, variable mismatch, node(id:), viewer.repositories, search().
  for (const bad of [
    JSON.stringify({
      query: 'query { repository(owner: "solforged", name: "other-private") { description } }',
    }),
    JSON.stringify({
      query: "query($o: String!, $r: String!) { repository(owner: $o, name: $r) { description } }",
      variables: { o: "solforged", r: "other-private" },
    }),
    JSON.stringify({ query: "query { viewer { repositories(first: 10) { nodes { name } } } }" }),
    JSON.stringify({ query: 'query { node(id: "R_kgDO123") { ... on Repository { name } } }' }),
    JSON.stringify({ query: 'query { search(query: "org:solforged", type: REPOSITORY, first: 5) { nodes { ... on Repository { name } } } }' }),
    "not json",
  ]) {
    const res = evaluateGithubAccess("ro", repos, githubRequestScope("api.github.com", "POST", "/graphql", bad));
    assert.equal(res.block, true, bad);
    assert.equal(res.inject, false, bad);
  }
});
