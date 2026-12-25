// Decides which upstream Ruby tags the autobump workflow would add.
//
// Mirrors the version selection in .github/workflows/autobump.yml so the
// watcher only dispatches autobump when that run would actually add a recipe:
// the newest stable version of every series from 3.2 on, and prereleases of
// series that have no stable recipe yet. It also returns the older stable
// versions autobump falls back to while the newest has no tarball.

const PRERELEASE = /(preview|rc)/i;

function supportedSeries(minor) {
  const [major, min] = minor.split(".").map(Number);
  return major > 3 || (major === 3 && min >= 2);
}

function compareVersions(a, b) {
  const pa = a.split(".").map(Number);
  const pb = b.split(".").map(Number);
  for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
    const d = (pa[i] ?? 0) - (pb[i] ?? 0);
    if (d !== 0) return d;
  }
  return 0;
}

// v3_4_13 -> 3.4.13, v4.0.10 -> 4.0.10
function stableVersion(tag) {
  return tag.replace(/^v/, "").replace(/_/g, ".");
}

// v3_4_0_preview1 -> 3.4.0-preview1, v4.1.0-preview1 -> 4.1.0-preview1
function prereleaseVersion(tag) {
  if (tag.includes(".")) return tag.replace(/^v/, "");
  return stableVersion(tag)
    .replace(/\.(preview)/i, "-$1")
    .replace(/\.(rc)/i, "-$1");
}

// The URL autobump downloads for a version.
export function tarballUrl(version) {
  const series = version.match(/^\d+\.\d+/)[0];
  return `https://cache.ruby-lang.org/pub/ruby/${series}/ruby-${version}.tar.gz`;
}

// Returns [{ version, tag }] for every tag autobump would try.
export function missingVersions(tags, recipeVersions) {
  const recipes = new Set(recipeVersions);
  // A prerelease is superseded once its series has a stable recipe, not just a
  // stable tag, which can come hours before the tarball.
  const stableSeries = new Set(
    recipeVersions.filter((v) => /^\d+\.\d+\.\d+$/.test(v)).map((v) => v.match(/^\d+\.\d+/)[0]),
  );
  const missing = [];

  const stable = [];
  for (const tag of tags) {
    if (PRERELEASE.test(tag)) continue;
    const version = stableVersion(tag);
    if (/^\d+\.\d+\.\d+$/.test(version)) stable.push({ version, tag });
  }

  // Newest first, down to the newest one with a recipe: if the newest is only
  // tagged, an older one may still be ready.
  stable.sort((a, b) => compareVersions(b.version, a.version));
  const upToDate = new Set();
  for (const entry of stable) {
    const minor = entry.version.split(".").slice(0, 2).join(".");
    if (!supportedSeries(minor) || upToDate.has(minor)) continue;
    if (recipes.has(entry.version)) upToDate.add(minor);
    else missing.push(entry);
  }

  for (const tag of tags) {
    if (!PRERELEASE.test(tag)) continue;
    const version = prereleaseVersion(tag);
    // The versions bin/update-ruby-recipe accepts.
    if (!/^\d+\.\d+\.\d+-(preview|rc)\d+$/i.test(version)) continue;
    const minor = version.match(/^\d+\.\d+/)[0];
    if (!supportedSeries(minor)) continue;
    if (stableSeries.has(minor)) continue;
    if (!recipes.has(version)) missing.push({ version, tag });
  }

  return missing;
}

// Reads the version keys under `rubies:` in recipes/rubies.yml. The file is
// machine-written by bin/update-ruby-recipe, so a line scan is enough and
// keeps the worker free of a YAML dependency.
export function recipeVersions(yaml) {
  const versions = [];
  let inRubies = false;
  for (const line of yaml.split("\n")) {
    if (/^\S/.test(line)) {
      inRubies = /^rubies:\s*$/.test(line);
      continue;
    }
    if (!inRubies) continue;
    const m = line.match(/^ {2}(['"]?)([^\s'":#][^'":]*)\1:\s*$/);
    if (m) versions.push(m[2]);
  }
  return versions;
}
