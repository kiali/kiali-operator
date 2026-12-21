#!/bin/bash

# This script verifies that Kiali Server permissions defined in the operator role templates
# are correctly mirrored in the operator's own permissions (CSV files and helm chart).
# This ensures the operator has the necessary permissions to create the Kiali Server roles.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Will be set after log functions are defined
ROOT_DIR=""
REPO_TYPE=""
TEMP_DIR="$(mktemp -d)"
trap 'rm -rf "${TEMP_DIR}"' EXIT

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Error counter
ERRORS=0

log_error() {
    echo -e "${RED}ERROR:${NC} $1" >&2
    ((ERRORS+=1))
}

log_success() {
    echo -e "${GREEN}SUCCESS:${NC} $1"
}

log_info() {
    echo "INFO: $1"
}

# Detect which repository we're running from based on directory structure
detect_repository_type() {
    if [[ -d "${SCRIPT_DIR}/../manifests/kiali-ossm" ]] && [[ -d "${SCRIPT_DIR}/../roles/default" ]]; then
        # Running from kiali-operator repository (has manifests and roles directories)
        ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
        REPO_TYPE="kiali-operator"
        log_info "Detected kiali-operator repository"
    elif [[ -d "${SCRIPT_DIR}/../kiali-server" ]] && [[ -d "${SCRIPT_DIR}/../kiali-operator" ]] && [[ -f "${SCRIPT_DIR}/../Makefile" ]] && grep -q "build-helm-charts" "${SCRIPT_DIR}/../Makefile" 2>/dev/null; then
        # Running from helm-charts repository (has kiali-server and kiali-operator chart directories)
        ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
        REPO_TYPE="helm-charts"
        log_info "Detected helm-charts repository"
    else
        # Fallback: assume kiali-operator for backward compatibility
        ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
        REPO_TYPE="kiali-operator"
        log_info "Unable to detect repository type, assuming kiali-operator"
    fi
}

# Compare the union of conditional rules so every install mode is covered.
extract_permissions() {
    local source_file="$1"
    local output_file="$2"
    local source_type="$3"

    log_info "Extracting permissions from ${source_file}"
    if ! python3 - "${source_file}" "${source_type}" 2> "${TEMP_DIR}/extract_stderr.txt" <<'PYTHON' | sort -u > "${output_file}"
from pathlib import Path
import re
import sys

import yaml

path = Path(sys.argv[1])
source = path.read_text()
if sys.argv[2] == 'template':
    # Preserve the YAML from every branch, stripping Jinja and Helm directives and comments.
    source = re.sub(r'{#.*?#}|{{-?\s*/\*.*?\*/\s*-?}}|{%.*?%}|{{.*?}}', '', source, flags=re.DOTALL)

# Every document is scanned so a template emitting multiple objects is not
# silently half-parsed; documents without rules (bindings, deployments)
# contribute nothing.
rules = []
try:
    for document in yaml.safe_load_all(source):
        if not document:
            continue
        if sys.argv[2] == 'csv':
            rules.extend(document['spec']['install']['spec']['clusterPermissions'][0]['rules'])
        else:
            rules.extend(document.get('rules') or [])
except yaml.YAMLError as e:
    print(f'ERROR: {path} is not valid YAML: {e}', file=sys.stderr)
    sys.exit(1)

for rule in rules:
    if 'nonResourceURLs' in rule:
        continue
    groups = rule.get('apiGroups') or []
    resources = rule.get('resources') or []
    verbs = rule.get('verbs') or []
    # A rule whose fields the tag-stripping left empty or unresolvable (a
    # field that was only a template tag) fails loudly with a named rule
    # rather than crashing on None or silently dropping its permissions.
    if not (groups and resources and verbs) or None in groups or None in resources or None in verbs:
        print(f'ERROR: rule with missing or empty apiGroups/resources/verbs in {path}: {rule}', file=sys.stderr)
        sys.exit(1)
    # Every role set the operator can render - the default templates and every
    # versioned set under roles/v*/ - must name every group, resource and verb
    # explicitly: wildcard permissions are rejected by restrictive RBAC
    # admission policies (e.g. AKS with Azure Policy/OPA Gatekeeper), which is
    # exactly what the explicit istio resource lists exist to avoid. Any "*"
    # inside an entry counts, not just a bare "*": Kubernetes also honors
    # subresource wildcards such as "*/status" (that subresource of every resource).
    wildcards = [field for field in ('apiGroups', 'resources', 'verbs') if any('*' in str(value) for value in rule.get(field) or [])]
    if wildcards:
        print(f'ERROR: rule in {path} uses wildcard "*" in {", ".join(wildcards)} - every group, resource and verb must be named explicitly: {rule}', file=sys.stderr)
        sys.exit(1)
    for group in groups:
        for resource in resources:
            for verb in verbs:
                print(f'{group}:{resource}:{verb}')
PYTHON
    then
        # Surface the python error (a clean validation message, or a YAML
        # parse failure naming the offending line) and stop with a named file
        # instead of dying on a bare traceback.
        cat "${TEMP_DIR}/extract_stderr.txt" >&2
        log_error "Could not extract permissions from ${source_file} - see the error above"
        exit 1
    fi
    if [[ ! -s "${output_file}" ]]; then
        log_error "No resource permissions extracted from ${source_file}"
        exit 1
    fi
}

# Extract a set of server-side RBAC templates into one permissions file,
# recording each template's extraction so failure reports can name the
# template responsible for a missing permission.
extract_server_templates() {
    local template_dir="$1"
    local perms_file="$2"
    shift 2

    > "${perms_file}"
    local template
    for template in "$@"; do
        local one_file="${TEMP_DIR}/$(echo "${template}" | tr '/' '_').perms"
        extract_permissions "${template_dir}/${template}" "${one_file}" template
        echo "${template}:${one_file}" >> "${TEMP_DIR}/server_templates.list"
        cat "${one_file}" >> "${perms_file}"
    done
    # The set file feeds comm directly (upstream comparison), so it must be
    # globally sorted, not just per template.
    sort -u -o "${perms_file}" "${perms_file}"
}

# Compare two permission sets and store results
compare_permissions() {
    local file1="$1"
    local file2="$2"
    local name1="$3"
    local name2="$4"

    local missing_in_2="${TEMP_DIR}/missing_in_${name2}"

    # Find permissions in file1 but not in file2. Extraction rejects
    # wildcards, so every permission is an exact group:resource:verb line
    # and a plain set difference is a complete comparison.
    comm -23 "${file1}" "${file2}" > "${missing_in_2}"

    local missing_count=$(wc -l < "${missing_in_2}")

    # Store result for later reporting
    echo "${name2}:${missing_count}:${missing_in_2}" >> "${TEMP_DIR}/comparison_results"
}

# Report all comparison results
report_results() {
    if [[ ! -f "${TEMP_DIR}/comparison_results" ]]; then
        log_error "No comparison results found"
        return 1
    fi

    while IFS=':' read -r name2 missing_count missing_file; do
        if [[ ${missing_count} -gt 0 ]]; then
            log_error "Missing permissions in ${name2} (found in Kiali-Server):"
            # Group permissions by API group and resource, then collect verbs,
            # naming the server template that carries each missing permission.
            python3 - "${missing_file}" "${TEMP_DIR}/server_templates.list" <<'PYTHON'
import sys
from collections import defaultdict

missing_file, templates_file = sys.argv[1], sys.argv[2]

# Per-template permission sets, to report which template needs each permission
templates = []
with open(templates_file) as f:
    for line in f:
        line = line.strip()
        if not line:
            continue
        name, path = line.split(':', 1)
        with open(path) as template_file:
            templates.append((name, set(filter(None, template_file.read().splitlines()))))

# Group permissions by api:resource
grouped = defaultdict(set)
with open(missing_file) as f:
    for line in f:
        line = line.strip()
        if line:
            parts = line.split(':')
            if len(parts) == 3:
                api_group, resource, verb = parts
                grouped[f'{api_group}:{resource}'].add(verb)

# Output grouped permissions with the templates that introduced them
for api_resource, verbs in sorted(grouped.items()):
    verb_list = ','.join(sorted(verbs))
    sources = [name for name, perms in templates if any(f'{api_resource}:{verb}' in perms for verb in verbs)]
    print(f'  - {api_resource} [{verb_list}] (from: {", ".join(sources)})')
PYTHON
            echo
        else
            log_success "Kiali-Server and ${name2} permissions match (all required permissions present)"
        fi
    done < "${TEMP_DIR}/comparison_results"
}

# Find the latest kiali-upstream version. The trailing "|| true" keeps
# set -e/pipefail from aborting on an empty match or a missing directory -
# an empty result is handled by the caller's not-found message.
find_latest_upstream_version() {
    find "${ROOT_DIR}/manifests/kiali-upstream" -maxdepth 1 -type d -name "[0-9]*" | \
    grep -E '/[0-9]+\.[0-9]+\.[0-9]+$' | \
    sort -V | \
    tail -1 || true
}

main() {
    # Detect repository type first
    detect_repository_type

    log_info "Starting Kiali Server permissions verification..."
    echo

    # Check required tools
    for tool in yq python3; do
        if ! command -v "${tool}" &> /dev/null; then
            log_error "Required tool '${tool}' is not installed"
            exit 1
        fi
    done

    # Server-side RBAC templates the operator renders for the Kiali service
    # account. Every template is extracted (union of conditional rule
    # branches) so the operator's own RBAC is verified against everything it
    # may grant in any install mode. The kubernetes set is compared against
    # the upstream CSV (community, no OpenShift rules); the union of both sets
    # is compared against the OSSM CSV and the operator helm chart.
    local template_dir=""
    local k8s_templates=()
    local os_templates=()
    local kiali_ossm_csv=""
    local kiali_upstream_csv=""
    local helm_chart=""

    if [[ "${REPO_TYPE}" == "helm-charts" ]]; then
        # Running from helm-charts repository - compare helm server vs helm operator
        template_dir="${ROOT_DIR}/kiali-server/templates"
        k8s_templates=(role.yaml role-viewer.yaml cluster-scoped-permissions-clusterrole.yaml clusterrole-openshift.yaml)
        os_templates=("${k8s_templates[@]}")  # Same set for both
        helm_chart="${ROOT_DIR}/kiali-operator/templates/clusterrole.yaml"
        # Skip CSV files when running from helm-charts
        kiali_ossm_csv=""
        kiali_upstream_csv=""
    else
        # Running from kiali-operator repository - original behavior plus the
        # viewer, cluster-scoped-permissions and openshift ClusterRole templates.
        # Every version-specific role set under roles/<version>/kiali-deploy is
        # unioned in, because the operator renders the matching set when a Kiali
        # CR requests an older supported operand version (see
        # playbooks/kiali-default-supported-images.yml), and the operator's own
        # RBAC must be a superset of everything any of those sets grants or the
        # Role creation fails RBAC escalation.
        template_dir="${ROOT_DIR}/roles"
        k8s_templates=()
        os_templates=()
        local version_dir version_name template
        local version_names=()
        for version_dir in "${template_dir}"/*/kiali-deploy/templates; do
            version_name="${version_dir#"${template_dir}/"}"
            version_name="${version_name%%/*}"
            version_names+=("${version_name}")
            for template in kubernetes/role.yaml kubernetes/role-viewer.yaml kubernetes/cluster-scoped-permissions-clusterrole.yaml; do
                [[ -f "${version_dir}/${template}" ]] && k8s_templates+=("${version_name}/kiali-deploy/templates/${template}")
            done
            for template in openshift/role.yaml openshift/role-viewer.yaml openshift/cluster-scoped-permissions-clusterrole.yaml openshift/clusterrole-openshift.yaml; do
                [[ -f "${version_dir}/${template}" ]] && os_templates+=("${version_name}/kiali-deploy/templates/${template}")
            done
        done
        if [[ ${#k8s_templates[@]} -eq 0 || ${#os_templates[@]} -eq 0 ]]; then
            log_error "No server role templates found under ${template_dir}"
            exit 1
        fi
        log_info "Verifying server role templates for operand versions: ${version_names[*]}"
        kiali_ossm_csv="${ROOT_DIR}/manifests/kiali-ossm/manifests/kiali.clusterserviceversion.yaml"
        helm_chart="${ROOT_DIR}/../helm-charts/kiali-operator/templates/clusterrole.yaml"
    fi

    # Find latest upstream version (only for kiali-operator repo)
    if [[ "${REPO_TYPE}" == "kiali-operator" ]]; then
        local latest_upstream_dir
        latest_upstream_dir=$(find_latest_upstream_version)
        if [[ -z "${latest_upstream_dir}" ]]; then
            log_error "Could not find latest kiali-upstream version"
            exit 1
        fi
        kiali_upstream_csv="${latest_upstream_dir}/manifests/kiali.v*.clusterserviceversion.yaml"
        kiali_upstream_csv=$(echo ${kiali_upstream_csv}) # Expand glob

        log_info "Using latest upstream CSV: ${kiali_upstream_csv}"
        echo
    fi

    # Check if required files exist
    local required_files=()
    local template
    for template in "${k8s_templates[@]}" "${os_templates[@]}"; do
        required_files+=("${template_dir}/${template}")
    done

    # Add CSV files only for kiali-operator repo
    if [[ "${REPO_TYPE}" == "kiali-operator" ]]; then
        if [[ -n "${kiali_ossm_csv}" ]]; then
            required_files+=("${kiali_ossm_csv}")
        fi
        if [[ -n "${kiali_upstream_csv}" ]]; then
            required_files+=("${kiali_upstream_csv}")
        fi
    fi

    for file in "${required_files[@]}"; do
        if [[ ! -f "${file}" ]]; then
            log_error "File not found: ${file}"
            exit 1
        fi
    done

    # Check if helm chart exists (optional)
    local check_helm_chart=true
    if [[ -n "${helm_chart}" ]] && [[ ! -f "${helm_chart}" ]]; then
        echo "DEBUG: Helm chart not found at ${helm_chart} - skipping helm chart permission check"
        check_helm_chart=false
    elif [[ -z "${helm_chart}" ]]; then
        echo "DEBUG: Helm chart path not defined for ${REPO_TYPE} repository - skipping helm chart permission check"
        check_helm_chart=false
    fi

    # Extract permissions from each source (already normalized)
    local kiali_k8s_perms="${TEMP_DIR}/kiali_k8s_perms.txt"
    local kiali_os_perms="${TEMP_DIR}/kiali_os_perms.txt"
    local ossm_csv_perms="${TEMP_DIR}/ossm_csv_perms.txt"
    local upstream_csv_perms="${TEMP_DIR}/upstream_csv_perms.txt"
    local helm_perms="${TEMP_DIR}/helm_perms.txt"

    # Default (current operand version) template sets. Only the OSSM operator
    # supports installing older operand versions, so the OSSM CSV is verified
    # against the union of every versioned role set below, while the upstream
    # CSV and the operator helm chart are verified against the current
    # version's grants only. In the helm-charts repo the chart is the whole
    # server surface, so the default sets are the full sets.
    local default_k8s_templates=()
    local default_os_templates=()
    if [[ "${REPO_TYPE}" == "helm-charts" ]]; then
        default_k8s_templates=("${k8s_templates[@]}")
        default_os_templates=("${os_templates[@]}")
    else
        local template
        for template in "${k8s_templates[@]}"; do
            [[ "${template}" == default/* ]] && default_k8s_templates+=("${template}")
        done
        for template in "${os_templates[@]}"; do
            [[ "${template}" == default/* ]] && default_os_templates+=("${template}")
        done
    fi

    local default_k8s_perms="${TEMP_DIR}/default_k8s_perms.txt"
    local default_os_perms="${TEMP_DIR}/default_os_perms.txt"

    > "${TEMP_DIR}/server_templates.list"

    extract_server_templates "${template_dir}" "${default_k8s_perms}" "${default_k8s_templates[@]}"
    if [[ "$(IFS=,; echo "${default_k8s_templates[*]}")" != "$(IFS=,; echo "${default_os_templates[*]}")" ]]; then
        extract_server_templates "${template_dir}" "${default_os_perms}" "${default_os_templates[@]}"
    else
        # Use same permissions for both when it's the same set
        cp "${default_k8s_perms}" "${default_os_perms}"
    fi

    # Union across every versioned role set (operator repo only; in the
    # helm-charts repo this re-extracts the same chart templates).
    > "${TEMP_DIR}/server_templates.list"

    extract_server_templates "${template_dir}" "${kiali_k8s_perms}" "${k8s_templates[@]}"
    local k8s_templates_list
    local os_templates_list
    k8s_templates_list="$(IFS=,; echo "${k8s_templates[*]}")"
    os_templates_list="$(IFS=,; echo "${os_templates[*]}")"
    if [[ "${k8s_templates_list}" != "${os_templates_list}" ]]; then
        extract_server_templates "${template_dir}" "${kiali_os_perms}" "${os_templates[@]}"
    else
        # Use same permissions for both when it's the same set
        cp "${kiali_k8s_perms}" "${kiali_os_perms}"
    fi

    # Extract CSV permissions only for kiali-operator repo
    if [[ "${REPO_TYPE}" == "kiali-operator" ]]; then
        if [[ -n "${kiali_ossm_csv}" ]]; then
            extract_permissions "${kiali_ossm_csv}" "${ossm_csv_perms}" csv
        fi
        if [[ -n "${kiali_upstream_csv}" ]]; then
            extract_permissions "${kiali_upstream_csv}" "${upstream_csv_perms}" csv
        fi
    fi

    if [[ "${check_helm_chart}" == "true" ]]; then
        extract_permissions "${helm_chart}" "${helm_perms}" template
    fi

    # Combine Kiali server permissions (union of k8s and openshift)
    local combined_kiali_perms="${TEMP_DIR}/combined_kiali_perms.txt"
    cat "${kiali_k8s_perms}" "${kiali_os_perms}" | sort | uniq > "${combined_kiali_perms}"
    local default_combined_perms="${TEMP_DIR}/default_combined_perms.txt"
    cat "${default_k8s_perms}" "${default_os_perms}" | sort | uniq > "${default_combined_perms}"

    echo
    log_info "Comparing permissions..."
    echo

    # Initialize results file
    > "${TEMP_DIR}/comparison_results"

    # Compare Kiali server permissions against operator permissions (collect results)
    if [[ "${REPO_TYPE}" == "kiali-operator" ]]; then
        if [[ -n "${kiali_ossm_csv}" ]]; then
            # The OSSM operator supports installing older operand versions,
            # so it must cover every versioned role set (all apiGroups and
            # platforms).
            compare_permissions "${combined_kiali_perms}" "${ossm_csv_perms}" "Kiali-Server" "OSSM-CSV"
        fi
        if [[ -n "${kiali_upstream_csv}" ]]; then
            # The upstream operator only supports the current operand version,
            # and the upstream CSV is non-OpenShift-only, so only check against
            # the default kubernetes role templates.
            compare_permissions "${default_k8s_perms}" "${upstream_csv_perms}" "Kiali-Server" "Upstream-CSV"
        fi
    fi

    if [[ "${check_helm_chart}" == "true" ]]; then
        compare_permissions "${default_combined_perms}" "${helm_perms}" "Kiali-Server" "Helm-Chart"
    fi

    # Report all results
    report_results

    # Summary
    echo "=============================================="
    if [[ ${ERRORS} -eq 0 ]]; then
        log_success "All permission checks passed!"
        exit 0
    else
        log_error "Some permissions are missing"
        echo
        echo "Action required: Add missing permissions to the operator roles."
        echo "The operator needs all Kiali Server permissions to be able to create the server roles."
        exit 1
    fi
}

main "$@"
