#!/usr/bin/env bash
# Protects the default branch and the version tags of the GitHub repository.
#
# Usage: scripts/protect-main.sh [--apply]
#
# Without --apply the script prints the current and the target settings and changes nothing.
# With --apply it sets them. It is safe to run again: rulesets are found by name and updated.
#
# Target settings:
# - Repository: no auto-merge, squash merges only, merged branches are deleted.
# - Actions: the workflow token is read-only and cannot approve pull requests; workflows from
#   outside contributors wait for approval.
# - Ruleset "Protect main" on the default branch, with no bypass: changes come only through a pull
#   request with resolved conversations and a passing "test" check from GitHub Actions on an
#   up-to-date branch; no deletion, no force push, linear history.
# - Ruleset "Protect version tags" on tags like 1.2.3: no deletion, no update, no force push.
#   To remove a bad tag, set this ruleset to "disabled" on GitHub first.
#
# Rulesets need a public repository (or a paid plan for a private one).
# Requirements: gh (logged in as a repository admin), jq.
set -euo pipefail

usage() {
    echo "Usage: $0 [--apply]" >&2
    exit 2
}

fail() {
    echo "error: $*" >&2
    exit 1
}

step() {
    echo "==> $*"
}

apply=false
if [[ $# -eq 1 ]]; then
    [[ $1 == "--apply" ]] || usage
    apply=true
elif [[ $# -gt 1 ]]; then
    usage
fi

command -v gh >/dev/null || fail "gh is not installed"
command -v jq >/dev/null || fail "jq is not installed"
gh auth status >/dev/null 2>&1 || fail "gh is not logged in; run: gh auth login"

# The status check must come from GitHub Actions (app ID 15368), so another app cannot report "test".
readonly required_check="test"
readonly github_actions_app_id=15368

repository=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
permission=$(gh repo view --json viewerPermission --jq .viewerPermission)
visibility=$(gh repo view --json visibility --jq .visibility)
[[ $permission == "ADMIN" ]] || fail "you need admin rights on $repository (you have: $permission)"
[[ $visibility == "PUBLIC" ]] \
    || fail "$repository is $visibility; GitHub allows rulesets on free plans only for public repositories"

repository_settings=$(jq -n '{
    allow_auto_merge: false,
    allow_merge_commit: false,
    allow_rebase_merge: false,
    allow_squash_merge: true,
    delete_branch_on_merge: true
}')

workflow_permissions=$(jq -n '{
    default_workflow_permissions: "read",
    can_approve_pull_request_reviews: false
}')

fork_approval=$(jq -n '{approval_policy: "all_external_contributors"}')

main_ruleset=$(jq -n --arg check "$required_check" --argjson app "$github_actions_app_id" '{
    name: "Protect main",
    target: "branch",
    enforcement: "active",
    bypass_actors: [],
    conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
    rules: [
        {type: "deletion"},
        {type: "non_fast_forward"},
        {type: "required_linear_history"},
        {type: "pull_request", parameters: {
            required_approving_review_count: 0,
            dismiss_stale_reviews_on_push: true,
            require_code_owner_review: false,
            require_last_push_approval: false,
            required_review_thread_resolution: true,
            allowed_merge_methods: ["squash"]
        }},
        {type: "required_status_checks", parameters: {
            strict_required_status_checks_policy: true,
            do_not_enforce_on_create: false,
            required_status_checks: [{context: $check, integration_id: $app}]
        }}
    ]
}')

tag_ruleset=$(jq -n '{
    name: "Protect version tags",
    target: "tag",
    enforcement: "active",
    bypass_actors: [],
    conditions: {ref_name: {include: ["refs/tags/*.*.*"], exclude: []}},
    rules: [
        {type: "deletion"},
        {type: "non_fast_forward"},
        {type: "update"}
    ]
}')

# Prints the current and the target JSON side by side as a unified diff. Only the target keys are compared.
show_difference() {
    local title=$1 current=$2 target=$3
    local keys
    keys=$(jq -c 'keys' <<<"$target")
    echo "--- $title"
    if diff -u \
        --label current <(jq -S --argjson keys "$keys" 'with_entries(select(.key as $k | $keys | index($k)))' <<<"$current") \
        --label target <(jq -S . <<<"$target"); then
        echo "    (no change)"
    fi
}

# Prints the ID of the ruleset with this name, or nothing.
ruleset_id() {
    gh api "repos/$repository/rulesets" --jq ".[] | select(.name == \"$1\") | .id"
}

# Prints the current ruleset in the same shape as the target ruleset, or {} when it does not exist.
# GitHub adds default parameters that this script does not set (for example "required_reviewers"),
# so a rule's parameters are compared only by the keys that the target rule sets. A rule that the
# target does not have keeps all its parameters, so it shows up in the difference.
current_ruleset() {
    local target=$1 id
    id=$(ruleset_id "$(jq -r .name <<<"$target")")
    if [[ -z $id ]]; then
        echo '{}'
        return
    fi
    gh api "repos/$repository/rulesets/$id" | jq --argjson target "$target" '{
        name, target, enforcement, bypass_actors, conditions,
        rules: [.rules[] | . as $rule
            | ([$target.rules[] | select(.type == $rule.type) | .parameters] | first // null) as $target_parameters
            | {type}
            + (if $rule.parameters == null then {}
               elif $target_parameters == null then {parameters}
               else {parameters: ($rule.parameters | with_entries(select(.key as $key | $target_parameters | has($key))))}
               end)]
    }'
}

step "Comparing the settings of $repository"
show_difference "repository settings" "$(gh api "repos/$repository")" "$repository_settings"
show_difference "workflow token" "$(gh api "repos/$repository/actions/permissions/workflow")" "$workflow_permissions"
show_difference "outside contributor workflows" \
    "$(gh api "repos/$repository/actions/permissions/fork-pr-contributor-approval" 2>/dev/null || echo '{}')" \
    "$fork_approval"
show_difference "ruleset Protect main" "$(current_ruleset "$main_ruleset")" "$main_ruleset"
show_difference "ruleset Protect version tags" "$(current_ruleset "$tag_ruleset")" "$tag_ruleset"

if [[ $apply == false ]]; then
    echo
    echo "Dry run: nothing changed. Run again with --apply to set the target settings."
    exit 0
fi

# Creates the ruleset, or replaces the one with the same name.
put_ruleset() {
    local body=$1 name id
    name=$(jq -r .name <<<"$body")
    id=$(ruleset_id "$name")
    if [[ -z $id ]]; then
        gh api --method POST "repos/$repository/rulesets" --input - <<<"$body" >/dev/null
        echo "    created ruleset \"$name\""
    else
        gh api --method PUT "repos/$repository/rulesets/$id" --input - <<<"$body" >/dev/null
        echo "    updated ruleset \"$name\""
    fi
}

step "Applying the settings"
gh api --method PATCH "repos/$repository" --input - <<<"$repository_settings" >/dev/null
echo "    repository settings set"
gh api --method PUT "repos/$repository/actions/permissions/workflow" --input - <<<"$workflow_permissions" >/dev/null
echo "    workflow token set"
if gh api --method PUT "repos/$repository/actions/permissions/fork-pr-contributor-approval" \
    --input - <<<"$fork_approval" >/dev/null 2>&1; then
    echo "    outside contributor workflows set"
else
    echo "    warning: could not set the approval for outside contributor workflows." >&2
    echo "    Set it on GitHub: Settings > Actions > General > Approval for running fork pull request workflows." >&2
fi
put_ruleset "$main_ruleset"
put_ruleset "$tag_ruleset"

step "Done. Run the script again without --apply to check that nothing is left to change."
