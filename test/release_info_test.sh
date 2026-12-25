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
echo '{"publishedAt":"2026-12-25T04:00:00Z","body":"upstream notes","url":"https://example.com"}'
STUB
cat > "$work/stubs/git" <<'STUB'
#!/usr/bin/env bash
# git ls-remote --tags URL REF...
[ "$1" = ls-remote ] || { echo "unexpected git $*" >&2; exit 1; }
# Fail the first FIXTURE_FAILURES lookups.
echo x >> "$FIXTURE_CALLS"
[ "$(wc -l < "$FIXTURE_CALLS")" -gt "${FIXTURE_FAILURES:-0}" ] || exit 128
for ref in "${@:4}"; do
  if [ "$ref" = "refs/tags/$FIXTURE_TAG" ]; then
    printf '0000000000000000000000000000000000000000\t%s\n' "$ref"
  fi
done
STUB
printf '#!/usr/bin/env bash\n' > "$work/stubs/sleep"
chmod +x "$work"/stubs/*
export FIXTURE_CALLS="$work/calls"

failures=0

# run_info NAME VERSION TAG RELEASE EXPECTED_NOTES (TAG and RELEASE may be empty)
run_info() {
  local name=$1 version=$2 tag=$3 release=$4 expected=$5 got
  rm -f "$work/ruby_changelog.md" "$work/calls"
  if ! VERSION=$version FIXTURE_TAG=$tag FIXTURE_RELEASE=$release GITHUB_OUTPUT="$work/output" \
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

run_info "release, dotted tag" 4.1.0 v4.1.0 v4.1.0 "upstream notes"
run_info "release, underscore prerelease tag" 3.5.0-preview1 v3_5_0_preview1 v3_5_0_preview1 "upstream notes"
run_info "tag only, dotted" 4.1.0 v4.1.0 "" "$(link v4.1.0)"
run_info "tag only, underscore" 3.4.13 v3_4_13 "" "$(link v3_4_13)"
run_info "tag only, dotted prerelease" 4.1.0-preview2 v4.1.0-preview2 "" "$(link v4.1.0-preview2)"
run_info "tag only, underscore preview" 4.2.0-preview1 v4_2_0_preview1 "" "$(link v4_2_0_preview1)"
run_info "tag only, underscore rc" 4.2.0-rc1 v4_2_0_rc1 "" "$(link v4_2_0_rc1)"
run_info "no tag" 9.9.9 "" "" ""
FIXTURE_FAILURES=2 run_info "tag lookup recovers" 4.1.0 v4.1.0 "" "$(link v4.1.0)"
rm -f "$work/calls"
if VERSION=4.1.0 FIXTURE_TAG=v4.1.0 FIXTURE_RELEASE="" FIXTURE_FAILURES=3 GITHUB_OUTPUT="$work/output" \
  PATH="$work/stubs:$PATH" bash -e "$work/info.sh" > "$work/log" 2>&1; then
  echo "FAIL tag lookup keeps failing: the step passed"
  failures=$((failures + 1))
else
  echo "ok   tag lookup keeps failing"
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
