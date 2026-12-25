#!/usr/bin/env bash
# Exercises the "Get Ruby release info" step of .github/workflows/release.yml
# against fixtures: the notes come from upstream's GitHub release, or link to the
# tag's page while that release doesn't exist yet.
#
# The step is extracted from the workflow, so this tests the code that runs in
# CI. `gh` and `git ls-remote` are stubbed.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

ruby -ryaml -e '
  steps = YAML.load_file(ARGV.fetch(0)).fetch("jobs").fetch("create-release").fetch("steps")
  puts steps.find { |s| s["id"] == "ruby-release" }.fetch("run")
' "$root/.github/workflows/release.yml" > "$work/info.sh"
# Keep the notes inside the test's directory.
sed -i.bak "s|/tmp/ruby_changelog|$work/ruby_changelog|g" "$work/info.sh"

mkdir "$work/stubs"
cat > "$work/stubs/gh" <<'STUB'
#!/usr/bin/env bash
# gh release view TAG ...
[ "$3" = "$FIXTURE_RELEASE" ] || exit 1
printf '{"publishedAt":"2026-12-25T04:00:00Z","body":"%s","url":"https://github.com/ruby/ruby/releases/tag/%s"}\n' \
  "${FIXTURE_BODY-upstream notes}" "$3"
STUB
cat > "$work/stubs/git" <<'STUB'
#!/usr/bin/env bash
# git ls-remote --tags URL REF... An empty FIXTURE_TAG fails the lookup.
[ "$1" = ls-remote ] || { echo "unexpected git $*" >&2; exit 1; }
[ -n "$FIXTURE_TAG" ] || exit 128
for ref in "${@:4}"; do
  if [ "$ref" = "refs/tags/$FIXTURE_TAG" ]; then
    printf '0000000000000000000000000000000000000000\t%s\n' "$ref"
  fi
done
STUB
chmod +x "$work"/stubs/*

failures=0

# run_info NAME VERSION RELEASE_TAG EXPECTED_NOTES (an empty tag means no release)
# FIXTURE_TAG is the tag upstream has, FIXTURE_BODY the release's notes.
export FIXTURE_TAG=""
run_info() {
  local name=$1 version=$2 release=$3 expected=$4 got
  rm -f "$work/ruby_changelog.md"
  if ! VERSION=$version FIXTURE_RELEASE=$release GITHUB_OUTPUT="$work/output" \
    PATH="$work/stubs:$PATH" bash -e "$work/info.sh" > "$work/log" 2>&1; then
    cat "$work/log"
    echo "FAIL $name: step errored"
    failures=$((failures + 1))
    return
  fi
  got=$(cat "$work/ruby_changelog.md" 2>/dev/null || true)
  if [ "$got" = "$expected" ]; then
    echo "ok   $name"
  else
    echo "FAIL $name: expected '$expected', got '$got'"
    failures=$((failures + 1))
  fi
}

link() { echo "See [Ruby's release notes](https://github.com/ruby/ruby/releases/tag/$1)."; }

run_info "release, 4.x" 4.1.0 v4.1.0 "upstream notes"
run_info "release, 4.x prerelease" 4.1.0-preview2 v4.1.0-preview2 "upstream notes"
run_info "release, 3.x" 3.4.13 v3_4_13 "upstream notes"
run_info "release, 3.x prerelease" 3.5.0-preview1 v3_5_0_preview1 "upstream notes"
run_info "release, 4.x with an underscore tag" 4.2.0-rc1 v4_2_0_rc1 "upstream notes"
run_info "release, 3.x with a mixed tag" 3.5.0-preview1 v3_5_0-preview1 "upstream notes"
run_info "release, 3.x with a dotted tag" 3.4.13 v3.4.13 "upstream notes"
FIXTURE_BODY="" run_info "release without notes" 4.2.0-rc1 v4_2_0_rc1 "$(link v4_2_0_rc1)"
FIXTURE_TAG=v4.1.0 run_info "tag only, 4.x" 4.1.0 "" "$(link v4.1.0)"
FIXTURE_TAG=v3_4_13 run_info "tag only, 3.x" 3.4.13 "" "$(link v3_4_13)"
FIXTURE_TAG=v4_2_0_rc1 run_info "tag only, 4.x with an underscore tag" 4.2.0-rc1 "" "$(link v4_2_0_rc1)"
FIXTURE_TAG=v4_2_0 run_info "tag only, stable 4.x with an underscore tag" 4.2.0 "" "$(link v4_2_0)"
FIXTURE_TAG=v3_5_0-preview1 run_info "tag only, 3.x with a mixed tag" 3.5.0-preview1 "" "$(link v3_5_0-preview1)"
FIXTURE_TAG=v3.4.13 run_info "tag only, 3.x with a dotted tag" 3.4.13 "" "$(link v3.4.13)"
run_info "tag lookup fails, 4.x" 4.1.0 "" "$(link v4.1.0)"
run_info "tag lookup fails, 4.x prerelease" 4.2.0-rc1 "" "$(link v4.2.0-rc1)"
run_info "tag lookup fails, 3.x" 3.4.13 "" "$(link v3_4_13)"
run_info "tag lookup fails, 3.x prerelease" 3.5.0-preview1 "" "$(link v3_5_0_preview1)"

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
