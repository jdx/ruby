#!/usr/bin/env bash
# Exercises the version steps of the `autobump` job in
# .github/workflows/autobump.yml against fixtures.
#
# The steps are extracted from the workflow, so this tests the code that runs in
# CI. `git`, `curl` and the bin/ scripts are stubbed. `gh` fails: a new Ruby has
# to be found from its tag, since its GitHub release can come hours later.
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

for kind in stable prerelease; do
  ruby -ryaml -e '
    steps = YAML.load_file(ARGV.fetch(0)).fetch("jobs").fetch("autobump").fetch("steps")
    puts steps.find { |s| s["name"] == "Check for #{ARGV.fetch(1)} Ruby versions" }.fetch("run")
  ' "$root/.github/workflows/autobump.yml" "$([ "$kind" = stable ] && echo "new stable" || echo prerelease)" > "$work/$kind.sh"
  # Keep the download inside the test's directory.
  sed -i.bak "s|/tmp/ruby.tar.gz|$work/ruby.tar.gz|g" "$work/$kind.sh"
done

mkdir -p "$work/stubs" "$work/repo/bin" "$work/repo/recipes"
cat > "$work/stubs/git" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  ls-remote)
    while read -r tag; do
      printf '0000000000000000000000000000000000000000\trefs/tags/%s\n' "$tag"
      printf '1111111111111111111111111111111111111111\trefs/tags/%s^{}\n' "$tag"
    done < "$FIXTURE_TAGS"
    ;;
  diff) exit 1 ;;
  add) ;;
  commit) echo "$3" >> "$COMMITS" ;;
  *) echo "unexpected git $*" >&2; exit 1 ;;
esac
STUB
cat > "$work/stubs/curl" <<'STUB'
#!/usr/bin/env bash
# curl -fsSL URL -o FILE --max-time SECONDS
# Without a limit, one stuck download uses up the job before its final push.
[ "$5" = --max-time ] || { echo "curl needs --max-time" >&2; kill "$PPID"; exit 1; }
version=${2##*/ruby-}
grep -qxF -- "${version%.tar.gz}" "$FIXTURE_TARBALLS" || exit 22
echo "$2" > "$4"
STUB
cat > "$work/stubs/gh" <<'STUB'
#!/usr/bin/env bash
echo "unexpected gh $*" >&2
exit 1
STUB
cat > "$work/repo/bin/update-ruby-recipe" <<'STUB'
#!/usr/bin/env bash
printf '  %s:\n    series: x\n' "$1" >> recipes/rubies.yml
STUB
printf '#!/usr/bin/env bash\n' > "$work/repo/bin/validate-recipes"
chmod +x "$work"/stubs/* "$work"/repo/bin/*

failures=0

# run_bump NAME "EXPECTED VERSIONS" "TAGS" "RECIPE VERSIONS" "TARBALLS" (space separated lists)
run_bump() {
  local name=$1 expected=$2 tags=$3 recipes=$4 tarballs=$5
  # shellcheck disable=SC2086
  printf '%s\n' $tags > "$work/tags"
  # shellcheck disable=SC2086
  printf '%s\n' $tarballs > "$work/tarballs"
  {
    echo "schema: 1"
    echo "rubies:"
    for v in $recipes; do echo "  $v:"; echo "    series: x"; done
  } > "$work/repo/recipes/rubies.yml"
  : > "$work/commits"
  : > "$work/log"
  local kind
  for kind in stable prerelease; do
    if ! (cd "$work/repo" && FIXTURE_TAGS="$work/tags" FIXTURE_TARBALLS="$work/tarballs" COMMITS="$work/commits" \
      PATH="$work/stubs:$PATH" bash -e "$work/$kind.sh") >> "$work/log" 2>&1; then
      cat "$work/log"
      echo "FAIL $name: $kind step errored"
      failures=$((failures + 1))
      return
    fi
  done
  local got
  got=$(sed 's/^Add Ruby //' "$work/commits" | paste -sd' ' -)
  if [ "$got" = "$expected" ]; then
    echo "ok   $name"
  else
    cat "$work/log"
    echo "FAIL $name: expected '$expected', got '$got'"
    failures=$((failures + 1))
  fi
}

# v1_9_3_preview1 has no matching stable tag (v1_9_3_551 has four parts), so only
# the 3.2 cutoff keeps it out.
old="v1_9_3_551 v1_9_3_preview1 v2_7_8 v3_1_6 v3_2_0_rc1 v3_3_0_preview1"
both="v3_2_11 v3_3_13 v3_4_12 v4.0.9"
current="3.2.11 3.3.13 3.4.12 4.0.9"

run_bump "recipes are current" "" \
  "$old $both" "$current" "1.9.3-preview1"
run_bump "new series after its previews" "4.1.0" \
  "$old $both v4.1.0-preview2 v4.1.0" "$current 4.1.0-preview2" "4.1.0"
run_bump "new stable, underscore tag" "3.4.13" \
  "$old $both v3_4_13" "$current" "3.4.13"
run_bump "new prerelease" "4.2.0-preview1" \
  "$old $both v4.2.0-preview1" "$current" "4.2.0-preview1"
run_bump "tag without a tarball doesn't hold back another version" "3.4.13" \
  "$old $both v3_4_13 v4.1.0" "$current" "3.4.13"
run_bump "prerelease of a series whose stable version is only tagged" "4.2.0-rc1" \
  "$old $both v4.2.0-rc1 v4.2.0" "$current" "4.2.0-rc1"
run_bump "prerelease superseded by a stable version from the same run" "4.2.0" \
  "$old $both v4.2.0-rc1 v4.2.0" "$current" "4.2.0-rc1 4.2.0"
run_bump "odd tag in a series of its own" "3.4.13" \
  "$old $both v4.3.0-test v4_4 v3_4_13" "$current" "3.4.13"
run_bump "odd prerelease tag whose tarball exists" "3.4.13 4.2.0-preview1" \
  "$old $both v3_4_13 v4.2.0-preview v4.2.0-rc1-test v4.2.0-preview1" "$current" \
  "3.4.13 4.2.0-preview 4.2.0-rc1-test 4.2.0-preview1"
run_bump "newest patch only tagged, older one ready" "3.4.13" \
  "$old $both v3_4_13 v3_4_14" "$current" "3.4.13"
run_bump "only the newest ready patch is added" "3.4.14" \
  "$old $both v3_4_13 v3_4_14" "$current" "3.4.13 3.4.14"

if [ "$failures" -ne 0 ]; then
  echo "$failures check(s) failed"
  exit 1
fi
