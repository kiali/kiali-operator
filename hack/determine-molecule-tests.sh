#!/bin/bash

# Determines which molecule scenarios should run for a change set, combining:
#   - the always-run baseline (config-values-test)
#   - scenarios whose own directory changed
#   - scenarios that reference a changed shared molecule/ asset (asserts/, common/, ...)
#   - scenarios named in "Molecule-Tests:" trailers ("all" runs everything).
#     Trailers are read from the commit messages in the range and, when the
#     PR_BODY environment variable is set (the CI workflow passes the GitHub
#     PR description), from the PR description too - so the scenario set can
#     be widened later by editing the PR description without rewriting commits.
#
# The reverse mapping for shared assets is computed from the actual
# include_tasks/import_tasks references in the scenario playbooks at run time,
# so it cannot drift from the real dependency graph.
#
# Usage: hack/determine-molecule-tests.sh [base-ref]   (default: origin/master)
# Prints the space-separated scenario list to stdout; diagnostics to stderr.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
BASE_REF="${1:-origin/master}"

cd "${ROOT_DIR}"

mapfile -t ALL_TESTS < <(ls -d molecule/*-test | xargs -n1 basename | sort)
if [ ${#ALL_TESTS[@]} -eq 0 ]; then
    echo "ERROR: No molecule scenarios found" >&2
    exit 1
fi

TESTS="config-values-test"
add_test() {
    [[ " $TESTS " == *" $1 "* ]] || TESTS="$TESTS $1"
}

CHANGED_FILES=$(git diff --name-only "${BASE_REF}...HEAD" || true)

# --- "Molecule-Tests:" trailers from the commit messages and the PR description:
#     "Molecule-Tests: <name>[, <name>...] | all"
collect_trailers() {
    git log --format="%B" "${BASE_REF}...HEAD" | sed -n 's/^[Mm]olecule-[Tt]ests:[[:space:]]*//p'
    if [ -n "${PR_BODY:-}" ]; then
        printf '%s\n' "${PR_BODY}" | sed -n 's/^[Mm]olecule-[Tt]ests:[[:space:]]*//p'
    fi
}
# GitHub PR descriptions and Windows-authored commit messages use CRLF line
# endings; strip the trailing carriage return so scenario names do not carry
# an invisible \r into the validation below.
TRAILER_TESTS=$(collect_trailers | sed 's/\r$//' | tr ',' ' ' | xargs -r -n1 echo | sort -u)

if [[ "${TRAILER_TESTS}" == *all* ]]; then
    echo "${ALL_TESTS[*]}"
    exit 0
fi

for t in $TRAILER_TESTS; do
    if [ ! -d "molecule/${t}" ]; then
        echo "ERROR: 'Molecule-Tests:' trailer names unknown scenario [${t}]. Available:" >&2
        printf '  %s\n' "${ALL_TESTS[@]}" >&2
        exit 1
    fi
    add_test "$t"
done

# --- Scenarios whose own directory changed
for s in $(echo "$CHANGED_FILES" | grep '^molecule/' | cut -d'/' -f2 | sort -u); do
    [[ "$s" == *-test ]] && add_test "$s"
done

# --- Shared molecule/ assets: derive the scenarios that reference them
for f in $(echo "$CHANGED_FILES" | grep -E '^molecule/.*\.ya?ml$' | grep -vE '^molecule/[^/]+-test/'); do
    suffix="${f#molecule/}"
    suffix="${suffix%.yml}"
    suffix="${suffix%.yaml}"
    users=$(grep -rl --include='*.yml' -- "${suffix}" molecule/*/ 2>/dev/null | cut -d'/' -f2 | sort -u || true)
    if [ -z "$users" ]; then
        echo "::warning::Changed shared molecule file [${f}] is not referenced by any scenario." >&2
    fi
    for s in $users; do
        [[ "$s" == *-test ]] && add_test "$s"
    done
done

echo "${TESTS}"
