// Cloudflare Worker that watches for new Ruby releases every minute and
// dispatches jdx/ruby's autobump workflow as soon as one appears.
//
// GitHub's own scheduled runs are too unreliable for this: the hourly autobump
// cron fires only every few hours. Autobump stays the one place that writes
// recipes; this worker only decides when to start it.

import { missingVersions, recipeVersions, tarballUrl } from "./versions.mjs";

const UPSTREAM = "ruby/ruby";
const WORKFLOW = "autobump.yml";

// How long to wait after the last autobump run before dispatching again, by
// how long ago the missing version's tarball was uploaded. A fresh one is
// retried often; an older one backs off so a version autobump can't add doesn't
// start a run every few minutes forever. Past a day, the hourly cron and its
// failure email take over.
export function cooldownMinutes(ageMinutes) {
  if (ageMinutes < 120) return 3;
  if (ageMinutes < 24 * 60) return 30;
  return null; // also when the upload time is unknown (NaN), so retries always end
}

async function github(env, path, init = {}) {
  const res = await fetch(`https://api.github.com${path}`, {
    ...init,
    headers: {
      accept: "application/vnd.github+json",
      authorization: `Bearer ${env.GITHUB_TOKEN}`,
      "user-agent": "jdx-ruby-release-watcher",
      "x-github-api-version": "2022-11-28",
      ...(init.body ? { "content-type": "application/json" } : {}),
      ...init.headers,
    },
  });
  if (!res.ok) {
    throw new Error(`GitHub ${init.method ?? "GET"} ${path}: ${res.status} ${await res.text()}`);
  }
  return res;
}

// When the version's source tarball was uploaded, NaN if the server doesn't say,
// or null if it isn't there yet.
// Upstream pushes the tag first and the tarball up to a few hours later.
async function tarballUploaded(version) {
  const url = tarballUrl(version);
  // The timeout keeps one stuck lookup from holding back a version that is ready.
  const res = await fetch(url, {
    method: "HEAD",
    cache: "no-store",
    signal: AbortSignal.timeout(10_000),
  });
  if (res.status === 404) return null;
  if (!res.ok) throw new Error(`HEAD ${url}: ${res.status}`);
  return Date.parse(res.headers.get("last-modified") ?? "");
}

export async function check(env, now = Date.now()) {
  const repo = env.REPO;
  // Tags, not GitHub releases: upstream can publish the release hours after the
  // tarball (4.1.0), and autobump doesn't need it. This endpoint isn't paginated.
  const [refs, recipes] = await Promise.all([
    github(env, `/repos/${UPSTREAM}/git/matching-refs/tags/v`).then((r) => r.json()),
    github(env, `/repos/${repo}/contents/recipes/rubies.yml?ref=main`, {
      headers: { accept: "application/vnd.github.raw+json" },
    }).then((r) => r.text()),
  ]);

  const tags = refs.map((r) => r.ref.replace(/^refs\/tags\//, ""));
  const missing = missingVersions(tags, recipeVersions(recipes)).map((m) => m.version);
  if (missing.length === 0) return { action: "none" };

  // A failed lookup must not hold back a version that is ready.
  const lookups = await Promise.allSettled(missing.map(tarballUploaded));
  const errors = lookups.filter((l) => l.status === "rejected").map((l) => l.reason);
  const ready = missing
    .map((version, i) => ({ version, uploaded: lookups[i].value ?? null }))
    .filter((r) => r.uploaded !== null);
  if (ready.length === 0) {
    if (errors.length > 0) throw errors[0];
    return { action: "no-tarball", versions: missing };
  }
  for (const error of errors) console.error(error);
  const versions = ready.map((r) => r.version);
  const cooldowns = ready
    .map(({ uploaded }) => cooldownMinutes((now - uploaded) / 60000))
    .filter((c) => c !== null);
  if (cooldowns.length === 0) return { action: "stale", versions };
  const cooldown = Math.min(...cooldowns);

  // Newest first. Look past the newest run: a queued run that concurrency
  // cancelled can sit on top while an older one is still working.
  const { workflow_runs: runs } = await github(
    env,
    `/repos/${repo}/actions/workflows/${WORKFLOW}/runs?per_page=20`,
  ).then((r) => r.json());
  const active = runs.find((r) => r.status !== "completed");
  if (active) {
    return { action: "running", versions, run: active.html_url };
  }
  const last = runs[0];
  if (last && now - Date.parse(last.created_at) < cooldown * 60000) {
    return { action: "cooldown", versions, run: last.html_url };
  }

  await github(env, `/repos/${repo}/actions/workflows/${WORKFLOW}/dispatches`, {
    method: "POST",
    body: JSON.stringify({ ref: "main", inputs: { rubies_only: "true" } }),
  });
  return { action: "dispatched", versions };
}

export default {
  async scheduled(_controller, env, ctx) {
    ctx.waitUntil(
      check(env).then((result) => console.log(JSON.stringify(result))),
    );
  },
};
