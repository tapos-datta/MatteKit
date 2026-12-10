#!/usr/bin/env bash
# Tags and publishes a MatteKit release.
#
# Usage: scripts/release.sh <MAJOR.MINOR.PATCH> [--push]
#
# The script checks the branch, the working tree, the tag and the CHANGELOG, then builds and tests the
# package. Without --push it only prints the commands it would run. With --push it creates an annotated
# tag, pushes it to origin and creates the GitHub release with the notes of that CHANGELOG section.
#
# Requirements: git, gh (logged in), Xcode command-line tools.
set -euo pipefail

usage() {
    echo "Usage: $0 <MAJOR.MINOR.PATCH> [--push]" >&2
    exit 2
}

fail() {
    echo "error: $*" >&2
    exit 1
}

step() {
    echo "==> $*"
}

[[ $# -ge 1 && $# -le 2 ]] || usage
version=$1
push=false
if [[ $# -eq 2 ]]; then
    [[ $2 == "--push" ]] || usage
    push=true
fi

# Swift Package Manager resolves plain semantic-version tags; a "v" prefix works but is not the convention here.
[[ $version =~ ^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$ ]] \
    || fail "the version must be MAJOR.MINOR.PATCH without a prefix, for example 0.3.0 (got: $version)"

command -v gh >/dev/null || fail "gh is not installed"
gh auth status >/dev/null 2>&1 || fail "gh is not logged in; run: gh auth login"

repository_root=$(git rev-parse --show-toplevel)
cd "$repository_root"

step "Checking the branch and the working tree"
git fetch --quiet --tags origin
default_branch=$(gh repo view --json defaultBranchRef --jq .defaultBranchRef.name)
current_branch=$(git branch --show-current)
[[ $current_branch == "$default_branch" ]] \
    || fail "check out $default_branch first (current: ${current_branch:-detached HEAD})"
[[ -z $(git status --porcelain) ]] || fail "the working tree has changes; commit or remove them first"
[[ $(git rev-parse HEAD) == $(git rev-parse "origin/$default_branch") ]] \
    || fail "$default_branch is not equal to origin/$default_branch; pull first"

step "Checking that tag $version is new"
if git rev-parse --quiet --verify "refs/tags/$version" >/dev/null; then
    fail "tag $version already exists locally"
fi
if git ls-remote --exit-code --tags origin "refs/tags/$version" >/dev/null; then
    fail "tag $version already exists on origin"
fi

step "Reading the CHANGELOG section for $version"
# The section starts at "## <version> — YYYY-MM-DD" and ends before the next "## " heading.
# Leading and trailing blank lines are removed.
release_notes=$(awk -v header="## $version — " '
    index($0, "## ") == 1 {
        if (found) exit
        if (index($0, header) == 1 && substr($0, length(header) + 1) ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]$/) {
            found = 1
            next
        }
    }
    found { lines[++count] = $0 }
    END {
        first = 1
        while (first <= count && lines[first] ~ /^[[:space:]]*$/) first++
        last = count
        while (last >= first && lines[last] ~ /^[[:space:]]*$/) last--
        for (i = first; i <= last; i++) print lines[i]
    }
' CHANGELOG.md)
[[ -n $release_notes ]] \
    || fail "CHANGELOG.md needs a section \"## $version — YYYY-MM-DD\" with at least one line"

step "Building and testing"
swift build
swift test
swift build -c release
xcodebuild -scheme MatteKit -destination 'generic/platform=iOS' -quiet build CODE_SIGNING_ALLOWED=NO </dev/null

notes_file=$(mktemp)
tag_message_file=$(mktemp)
trap 'rm -f "$notes_file" "$tag_message_file"' EXIT
printf '%s\n' "$release_notes" >"$notes_file"
# The tag message carries the notes too, so the release can be made again from the tag alone.
printf 'MatteKit %s\n\n%s\n' "$version" "$release_notes" >"$tag_message_file"

if [[ $push == false ]]; then
    step "Dry run: all checks passed. With --push the script runs:"
    echo "    git tag -a $version -F <\"MatteKit $version\" and the notes>"
    echo "    git push origin refs/tags/$version"
    echo "    gh release create $version --verify-tag --title \"MatteKit $version\" --notes-file <notes>"
    echo
    echo "Release notes:"
    sed 's/^/    /' "$notes_file"
    exit 0
fi

step "Creating tag $version"
git tag -a "$version" --cleanup=verbatim -F "$tag_message_file"

step "Pushing tag $version"
if ! git push origin "refs/tags/$version"; then
    fail "the push failed; the tag exists only locally. Remove it with: git tag -d $version"
fi

step "Creating the GitHub release"
if ! gh release create "$version" --verify-tag --title "MatteKit $version" --notes-file "$notes_file"; then
    fail "the tag is pushed, but the release failed. Retry with: gh release create $version --verify-tag --notes-from-tag"
fi

step "Released $version"
