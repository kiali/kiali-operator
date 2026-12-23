---
scribe:
  scan: "HEAD"
  freshness: 100
  human_input: 9
  completeness: 90
  inferred_sections:
    - id: "s1"
      heading: "Overview"
    - id: "s2"
      heading: "Test Scenarios"
    - id: "s3"
      heading: "Scenario Structure"
    - id: "s4"
      heading: "Common Infrastructure"
    - id: "s5"
      heading: "Shared Asserts"
    - id: "s6"
      heading: "Environment Variables"
    - id: "s7"
      heading: "Running Tests"
    - id: "external-auth-rotation-test-scenario"
      heading: "external-auth-rotation-test Scenario"
  watch_paths:
    - molecule/
  stale_flags: []
---

# Molecule Test Suite

> TL;DR: The `molecule/` directory holds integration test scenarios that run against a live Kubernetes/OpenShift cluster; each scenario installs the operator, applies a Kiali CR, asserts on resulting cluster state, and tears down — with shared `common/` tasks and `asserts/` playbooks for reuse.

## Overview

[Molecule](https://github.com/ansible-community/molecule) is the test framework used to integration-test the Kiali operator. Tests are **not unit tests** — they require a running cluster (Kubernetes or OpenShift) with Istio installed, and they exercise the full operator reconciliation loop.

Each scenario:
1. **Prepares** — installs the operator via Helm (`MOLECULE_OPERATOR_INSTALLER=helm`) or skips installation and uses an externally managed operator such as one installed via OLM (`MOLECULE_OPERATOR_INSTALLER=skip`)
2. **Converges** — applies a Kiali CR and waits for Kiali to become ready
3. **Verifies** — asserts on ConfigMap contents, pod state, RBAC resources, etc.
4. **Destroys** — removes the CR and operator, cleans up cluster state

The test driver runs inside a **Podman** container (Docker is no longer supported by the test runner). Actual cluster interaction uses `kubernetes.core` Ansible modules against a remote cluster. Direct `molecule` invocation is unsupported — all canonical execution goes through `hack/run-molecule-tests.sh` in the `kiali/kiali` parent repo, which manages the container lifecycle, mounts, and kubeconfig injection.

## Test Scenarios

| Scenario | What it tests |
|----------|--------------|
| `default` | Basic install with `cluster_wide_access: true`, anonymous auth |
| `accessible-namespaces-test` | Namespace discovery via discovery selectors; label management |
| `affinity-tolerations-resources-test` | Pod affinity, tolerations, and resource limits/requests |
| `cluster-wide-access-test` | CWA=true vs CWA=false RBAC mode transitions |
| `config-values-test` | Various CR spec values produce correct ConfigMap entries |
| `containers-test` | Additional pod containers and initContainers with security guardrails |
| `default-namespace-test` | Installing Kiali in the same namespace as the CR |
| `external-auth-rotation-test` | External auth secret rotation triggers reconciliation |
| `grafana-test` | Grafana integration settings propagated correctly |
| `header-auth-test` | Header-based authentication strategy |
| `instance-name-test` | Custom `deployment.instance_name` values |
| `jaeger-test` | Jaeger/Tempo tracing integration settings |
| `metrics-test` | Kiali metrics endpoint configuration |
| `null-cr-values-test` | Null/empty CR spec values fall back to defaults |
| `only-view-only-mode-test` | `deployment.view_only_mode: true` produces viewer-only RBAC |
| `openid-test` | OpenID Connect auth strategy (Kubernetes) |
| `openid-openshift-test` | OpenID Connect auth strategy on OpenShift |
| `os-console-links-test` | OpenShift ConsoleLink resources created correctly |
| `remote-cluster-resources-test` | `remote_cluster_resources_only: true` mode |
| `roles-test` | Per-namespace Role/RoleBinding creation |
| `rolling-restart-test` | ConfigMap changes trigger rolling restart of Kiali pod |
| `tls-profile-test` | TLS configuration and certificate handling; TLS adherence gate (`source: config` rejected under `StrictAllComponents`, with fan-out re-reconcile on adherence changes — strict-path assertions skip on clusters without the `TLSAdherence` feature gate) |
| `token-test` | Token-based auth strategy |
| `ossmconsole-default` | Basic OSSMConsole CR install and remove on OpenShift |
| `ossmconsole-config-values-test` | OSSMConsole config values propagated correctly |
| `ossmconsole-tls-profile-test` | OSSMC nginx TLS configuration follows the cluster TLS security profile (reads the current profile; never changes it) |

## Scenario Structure

Each scenario follows a standard Molecule directory layout:

```
molecule/<scenario>/
  molecule.yml      # Driver config, test sequence, group_vars
  converge.yml      # Apply CR and run operator (main test body)
  prepare-*.yml     # Optional: cluster setup before converge (e.g., create namespaces)
  destroy-*.yml     # Optional: scenario-specific cleanup
  kiali-cr.yaml     # Scenario-specific Kiali CR (not present in all scenarios)
```

Most scenarios include their own `kiali-cr.yaml`. The `default` scenario is an exception — it has no `kiali-cr.yaml` in its directory; instead its `molecule.yml` sets `cr_file_path` to point at the shared `molecule/kiali-cr.yaml` at the top of the molecule directory.

The `molecule.yml` defines:
- `driver.name: $DORP` — container runtime specified in scenario config; in practice the official runner (`run-molecule-tests.sh`) always uses Podman
- `provisioner.playbooks` — maps phases to playbooks in `molecule/default/` (shared destroy/prepare/cleanup)
- `scenario.test_sequence: [prepare, converge, destroy]`
- `group_vars.all` — default values for scenario variables

## Common Infrastructure

`molecule/common/` contains reusable task files included by Kiali scenarios. A parallel `molecule/ossmconsole-common/` directory provides equivalent shared tasks for OSSMConsole scenarios (`confirm_openshift.yml`, `set_ossmconsole_cr.yml`, `tasks.yml`, `wait_for_ossmconsole_cr_changes.yml`). Neither directory is a runnable scenario — they have no `molecule.yml`.

| File | Purpose |
|------|---------|
| `tasks.yml` | Collects CR, ConfigMap, Pod, and Deployment state into facts |
| `manage-operator.yml` | Installs/patches the operator deployment with env vars, waits for readiness |
| `manage-operator-olm.yml` | When `MOLECULE_OPERATOR_INSTALLER=skip`, patches env vars into an existing OLM-installed CSV rather than deploying the operator itself |
| `wait_for_kiali_running.yml` | Polls until Kiali pod is running and CR status is `Successful` |
| `wait_for_kiali_cr_changes.yml` | Waits for CR reconciliation to complete after a spec change |
| `set_kiali_cr.yml` | Applies a Kiali CR patch |
| `set_auth_strategy.yml` | Changes the auth strategy in the running CR |
| `set_view_only_mode.yml` / `unset_view_only_mode.yml` | Toggles view-only mode |
| `cluster-info.yml` | Detects OpenShift vs Kubernetes, sets `is_openshift` fact |
| `set_discovery_selectors_to_all.yml` | Sets discovery selectors to match all namespaces |
| `set_discovery_selectors_to_list.yml` | Sets discovery selectors to a specific namespace list |
| `purge-prometheus-data.yml` | Clears Prometheus data between test phases |
| `query-prometheus.yml` | Queries Prometheus for metric assertions |

## Shared Asserts

`molecule/asserts/` contains assertion playbooks and subdirectories reused across scenarios:

| Path | Asserts |
|------|---------|
| `pod_asserts.yml` | Kiali pod is Running, has correct image, security context |
| `configmap_asserts.yml` | Kiali ConfigMap has expected keys and values |
| `accessible_namespaces_contains.yml` | Discovery-resolved namespaces match expected list |
| `assert-api-namespaces-result.yml` | Kiali API returns expected namespace list |
| `roles-test/ro_role_asserts.yml` | Read-only Role assertions |
| `roles-test/rw_role_asserts.yml` | Read-write Role assertions |
| `roles-test/none_role_asserts.yml` | No-access Role assertions |
| `roles-test/ro_clusterrole_asserts.yml` | Read-only ClusterRole assertions |
| `roles-test/rw_clusterrole_asserts.yml` | Read-write ClusterRole assertions |
| `roles-test/none_clusterrole_asserts.yml` | No-access ClusterRole assertions |
| `token-test/assert-token-access.yml` | Token auth access assertions |

## CI Scenario Selection

The [Molecule Tests workflow](../../.github/workflows/molecule-tests.yml) picks scenarios with
`hack/determine-molecule-tests.sh`: the `config-values-test` baseline always runs, a scenario runs
when its own directory changed, and a changed shared asset (under `molecule/asserts/`,
`molecule/common/`, ...) selects every scenario whose playbooks reference it — the mapping is
grepped from the actual `include_tasks` references at run time. Run the script locally to see
exactly what CI will pick:

```
./hack/determine-molecule-tests.sh origin/master
```

Because role and playbook templates are baked into the operator image and affect every scenario,
changes under `roles/` or `playbooks/` cannot be mapped automatically — add a
`Molecule-Tests:` trailer to opt scenarios in. Trailers are read from the commit messages and,
in CI, from the PR description too (the workflow passes it as `PR_BODY`), so the set can be
widened later by editing the PR description without rewriting commits:

```
Molecule-Tests: roles-test cluster-wide-access-test
Molecule-Tests: all
```

Unknown scenario names fail the workflow with the available list; `all` runs every scenario.
Local runs only see commit-message trailers — the PR description is not available outside CI.

## Environment Variables

Molecule tests are controlled entirely by environment variables — no test code changes needed to switch configurations:

| Variable | Default | Purpose |
|----------|---------|---------|
| `CLUSTER_TYPE` | `openshift` | `minikube`, `kind`, or `openshift` — controls cluster-specific runner behavior |
| `MOLECULE_OPERATOR_INSTALLER` | `helm` | `helm` = runner installs operator via Helm; `skip` = operator already installed externally (e.g. OLM) |
| `MOLECULE_KIALI_OPERATOR_IMAGE_NAME` | `quay.io/kiali/kiali-operator` | Operator image; set to `dev` to use in-cluster registry |
| `MOLECULE_KIALI_OPERATOR_IMAGE_VERSION` | `latest` | Operator image tag |
| `MOLECULE_KIALI_IMAGE_NAME` | `quay.io/kiali/kiali` | Kiali server image |
| `MOLECULE_KIALI_IMAGE_VERSION` | `latest` | Kiali server image tag |
| `MOLECULE_KIALI_CR_SPEC_VERSION` | `default` | `spec.version` to set in the Kiali CR |
| `MOLECULE_OSSMCONSOLE_CR_SPEC_VERSION` | `default` | `spec.version` to set in the OSSMConsole CR |
| `MOLECULE_PLUGIN_IMAGE_NAME` | — | OSSMConsole plugin image |
| `MOLECULE_PLUGIN_IMAGE_VERSION` | — | OSSMConsole plugin image tag |
| `MOLECULE_PLUGIN_IMAGE_PULL_POLICY` | — | Pull policy for the plugin image |
| `MOLECULE_WAIT_RETRIES` | `360` | Number of polling retries when waiting for readiness |
| `MOLECULE_HELM_CHARTS_REPO` | — | Path to the helm-charts repo checkout |
| `MOLECULE_OPERATOR_PROFILER_ENABLED` | `true` | Enables Ansible task profiling in the operator |
| `MOLECULE_DUMP_LOGS_ON_ERROR` | `true` | Dump operator/Kiali logs when a test fails |
| `MOLECULE_MINIKUBE_IP` / `MOLECULE_KIND_IP` | — | Cluster IP used by some scenarios |
| `ALLOW_AD_HOC_KIALI_NAMESPACE` | `false` | Allow CR namespace ≠ install namespace (passed to operator) |
| `ALLOW_AD_HOC_KIALI_IMAGE` | `false` | Allow custom image in CR (passed to operator) |
| `ALLOW_ALL_ACCESSIBLE_NAMESPACES` | `false` | Allow `cluster_wide_access: true` (passed to operator) |
| `OPERATOR_IMAGE_PULL_SECRET_NAME` | — | Image pull secret name for the operator |

## Running Tests

Molecule tests **must be run from the `kiali/kiali` parent repo** (`~/source/kiali/kiali`), not from this repo. The `hack/run-molecule-tests.sh` script there handles building the driver container, mounting the operator repo, and injecting the kubeconfig. Running `molecule` directly is not supported.

**Prerequisites:** a running cluster (minikube, KinD, or OpenShift) with Istio installed, and no existing Kiali deployment.

### Minikube

```bash
export CLUSTER_TYPE=minikube
export MINIKUBE_PROFILE=ci
export DORP=podman
export CLIENT_EXE=kubectl

# Start cluster with Hydra (required for some tests)
./hack/k8s-minikube.sh --hydra-enabled true -mp ci start
./hack/istio/install-istio-via-istioctl.sh --client-exe ${CLIENT_EXE}

# Build and push dev images (if testing local changes)
make CLUSTER_TYPE=minikube MINIKUBE_PROFILE=ci build-ui build test cluster-push

# Run tests (-udi true = use dev images, -hcrp false = skip helm-charts pull, -at = which tests)
./hack/run-molecule-tests.sh \
  --client-exe "$(which kubectl)" \
  --cluster-type minikube \
  --minikube-profile ci \
  -udi true \
  -hcrp false \
  -at "token-test"
```

### KinD

```bash
export CLUSTER_TYPE=kind
export KIND_NAME=ci
export DORP=podman
export CLIENT_EXE=kubectl

./hack/start-kind.sh --name ${KIND_NAME} --enable-hydra true
./hack/istio/install-istio-via-istioctl.sh --client-exe ${CLIENT_EXE}
make CLUSTER_TYPE=kind KIND_NAME=ci build-ui build test cluster-push

./hack/run-molecule-tests.sh \
  --client-exe "$(which kubectl)" \
  --cluster-type kind \
  -udi true \
  -hcrp false \
  -at "token-test"
```

### OpenShift

```bash
export CLUSTER_TYPE=openshift
export DORP=podman
export CLIENT_EXE=oc

./hack/crc-openshift.sh start
./hack/istio/install-istio-via-istioctl.sh -c ${CLIENT_EXE}
make CLUSTER_TYPE=openshift build-ui build test cluster-push

./hack/run-molecule-tests.sh \
  --client-exe "$(which oc)" \
  --cluster-type openshift \
  -udi true \
  -hcrp false \
  -at "token-test"
```

### Key flags for `run-molecule-tests.sh`

| Flag | Purpose |
|------|---------|
| `-at` / `--all-tests` | Scenario name(s) to run (space-separated) |
| `-udi` / (implied) `--use-dev-images` | `true` = use locally pushed dev builds; `false` = use latest quay.io images |
| `-hcrp` / `--helm-charts-repo-pull` | `false` if your local helm-charts branch has no remote (avoids git pull errors) |
| `--cluster-type` | `minikube`, `kind`, or `openshift` |
| `--minikube-profile` | Minikube profile name (minikube only) |
| `-nd` / `--never-destroy` | Keep cluster resources after failure for debugging |
| `-d` / `--debug` | Enable Ansible debug output |

Under the hood the script runs tests inside a Podman container built from `molecule/docker/Dockerfile` in this repo — that image is based on Fedora (current release, so the test harness has an OpenSSL that supports ML-DSA) and adds ansible-core, molecule, jmespath, the `kubernetes` Python library, the Ansible collections from `requirements.yml`, and Helm. The image tag is derived from a hash of the Dockerfile and the requirements file it installs (see `MOLECULE_IMAGE` in the kiali repo `make/Makefile.molecule.mk`) — the tag changes automatically whenever the image contents change, so the build does not reuse a stale cached image. The operator repo is mounted into the container; KUBECONFIG is injected as a volume. Note that the collection requirements installed for the harness come from `molecule/docker/requirements.yml` (which overrides `requirements.yml` in the volume copy at run time, so molecule's prerun installs the same versions): the harness runs ansible-core 2.20 and needs a newer community.general for `json_query`, while the operator's own `requirements.yml` stays in parity with the downstream operator base image. (Docker is no longer supported; the `--docker-or-podman` flag is accepted for compatibility but podman is always used.)

## tls-profile-test Scenario (TLS adherence gate)

Beyond the auto/config source switching, `molecule/tls-profile-test/` verifies the operator's TLS adherence gate: on OpenShift, a Kiali CR with `deployment.tls_config.source: config` must fail its reconcile when `APIServer/cluster` `spec.tlsAdherence` is `StrictAllComponents`.

- **Scenario-start normalization** — the cluster's starting adherence is not guaranteed, so the scenario records it and normalizes it to `LegacyAdheringComponentsOnly` itself (only when needed); the original value is restored at the end. An originally-absent field ends at `LegacyAdheringComponentsOnly` because the API forbids removing the field once set (behaviorally identical to absent).
- **Strict-phase** — patches the cluster adherence to `StrictAllComponents`, then asserts the fan-out touches the Kiali CR (`operator.kiali.io/tls-adherence` annotation = `strict`), the reconcile fails with the gate message in the CR status (`type: Failure` condition), the deployment is **removed and the pods are gone** (a server that cannot comply serves nothing), and the ConfigMap is left as-is. Recovery is asserted in both directions: fixing the CR to `auto` reconciles and re-creates the deployment while still strict; flipping adherence back to Legacy stamps `non-strict` with Kiali staying healthy.
- **Feature-gate skip** — the `tlsAdherence` field is feature-gated (`TLSAdherence`), so on clusters without the gate the patch is silently pruned or rejected. Acceptance is detected by reading the value back (not by the patch result); when not accepted, the strict-path assertions are skipped with a notice and the scenario stays green — the legacy/inert paths still run fully.
- **No-op assertion** — invokes `playbooks/tls-profile-detected.yml` directly with a synthetic `apiserver` carrying an unrelated `spec.audit` change and asserts the Kiali CR touch annotation is unchanged (an unrelated APIServer edit must not re-reconcile the Kiali CRs).

## external-auth-rotation-test Scenario

`molecule/external-auth-rotation-test/` tests end-to-end credential rotation while Kiali is running — verifying that the CredentialManager picks up rotated secrets **without a pod restart**. The test design is intentionally full-stack (operator → Kubernetes → kubelet volume sync → fsnotify → Kiali → real HTTP call) because there is no way to fake kubelet volume propagation in a unit test, and the goal is confidence across every layer.

### What is tested

The scenario exercises rotation of all credential categories simultaneously:

| Credential type | How tested |
|---|---|
| Basic auth username + password | Rotated via Secret update; verified in echo server access logs |
| mTLS client cert + private key | Rotated via Secret update; CN change verified in echo server logs (`ssl_client_s_dn`) |
| Server CA (custom CA bundle) | Rotated via `kiali-cabundle` ConfigMap update; CredentialManager cert pool rebuild verified via negative test |
| ChatAI API keys (enabled providers/models) | `secret:` references mounted only when `enabled: true`; disabled providers/models assert NO volumes |

**Test infrastructure: grafana-echo.** A real nginx server (`molecule/external-auth-rotation-test/external-auth-rotation-resources.yaml`) acts as the Grafana endpoint. It:
- Serves TLS on port 8443 with mTLS client verification (`ssl_verify_client on`)
- Logs `auth="$http_authorization"` and `client_dn="$ssl_client_s_dn"` in every request
- Exposes `/api/search` returning a fake dashboard list so Kiali considers it a valid Grafana

**Test certificates.** Pre-generated self-signed certs live in `molecule/external-auth-rotation-test/certs/`:
- `ca-old.crt` / `ca-new.crt` — two CA generations
- `client-old.crt|key` / `client-new.crt|key` — client certs signed by each CA (CNs: `kiali-client-old`, `kiali-client-new`)
- `server-old.crt|key` / `server-new.crt|key` — server certs for the echo nginx

### Test flow (converge.yml)

1. **Initial state assertion** — Kiali starts with inline credentials (no `secret:` references); asserts no chat-ai secret volumes are mounted and ConfigMap has inline key strings.
2. **Create echo infrastructure** — creates Secrets (grafana-username, grafana-password, grafana-client-cert, grafana-client-key, grafana-client-ca, grafana-server-tls), the `kiali-cabundle` ConfigMap with the old CA, and the grafana-echo Deployment + Service.
3. **Switch CR to secret-based auth** — patches the Kiali CR to use `secret:grafana-username:value`, `secret:grafana-password:value`, `secret:grafana-client-cert:tls.crt`, `secret:grafana-client-key:tls.key` for Grafana auth, and `secret:chatai-*` refs for enabled ChatAI providers/models.
4. **Wait for operator reconciliation** — `wait_for_kiali_cr_changes.yml` waits for CR status to reach `Successful`.
5. **Pre-rotation verification** — triggers `GET /api/grafana` on the Kiali API; asserts echo server logs show `echo-user1:echo-pass1` credentials and `CN=kiali-client-old` in client DN.
6. **Rotate all credentials** — updates Secrets (username → `echo-user2`, password → `echo-pass2`, new client cert/key with `CN=kiali-client-new`, new server TLS cert/key); updates `kiali-cabundle` ConfigMap with `ca-new.crt`.
7. **Wait 90 seconds** — allows kubelet to propagate Secret/ConfigMap changes to the pod's projected volumes (Kubernetes guarantees eventual consistency, typically 60s; 90s is the test buffer).
8. **Post-rotation verification** — triggers `GET /api/grafana` again; asserts echo server logs show `echo-user2:echo-pass2` and `CN=kiali-client-new`. Asserts Kiali pod was **not restarted** (restart count unchanged, pod name unchanged).
9. **Negative CA test** — sets `additional-ca-bundle.pem` in `kiali-cabundle` to the **old** CA (which can't validate the new server cert). Waits 90s for propagation. Asserts Kiali returns `503` and logs contain TLS certificate error. This proves CredentialManager actually rebuilt the cert pool with the wrong CA.

### Key assertions

```yaml
# Pod restart check (no restart allowed)
- kiali_restart_count_after | int == kiali_restart_count_before | int
- kiali_pod_name_after == kiali_pod_name_before

# Post-rotation credential usage
- echo_logs_post | regex_search('auth="Basic <echo-user2:echo-pass2 b64>"')
- echo_logs_post | regex_search('client_dn="CN=kiali-client-new"')

# Negative: wrong CA causes TLS failure
# (Kiali returns 503; logs contain 'certificate signed by unknown authority')
```

### ChatAI secret gating

The scenario also verifies the operator's **`enabled` gate** for ChatAI secrets: secrets for `disabled-model` (model.enabled=false) and `disabled-provider` (provider.enabled=false) must **not** be mounted as volumes, even when `secret:` refs are present. This is asserted by checking that no volumes named `chat-ai-model-enabled-provider-disabled-model` or `chat-ai-provider-disabled-provider` exist in the pod spec.
