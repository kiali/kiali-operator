# Test certificates for external-auth-rotation-test

These are throwaway certificates used only by the molecule test scenario. They
are committed to the repo so test runs are deterministic and do not need
openssl at test time. They are NOT secrets.

They expire! The originals were generated with a 1-year validity and expired
on 2026-12-04, breaking the scenario in CI
(see https://github.com/kiali/kiali/issues/10654). Regenerated certs now use a
10-year validity. If a run fails with `x509: certificate signed by unknown
authority` or the Kiali log shows `Skipping invalid certificate ... certificate
expired on ...`, regenerate them with:

```bash
cd molecule/external-auth-rotation-test/certs
DAYS=3650

# Two CA generations ("old" and "new") so the test can simulate rotation.
openssl req -x509 -newkey rsa:2048 -sha256 -days $DAYS -nodes -subj "/CN=TestCA-Old" -out ca-old.crt -keyout ca-old.key
openssl req -x509 -newkey rsa:2048 -sha256 -days $DAYS -nodes -subj "/CN=TestCA-New" -out ca-new.crt -keyout ca-new.key

# Client certs (one per CA generation); the scenario asserts on the CNs.
openssl req -newkey rsa:2048 -sha256 -nodes -subj "/CN=kiali-client-old" -out client-old.csr -keyout client-old.key
openssl x509 -req -in client-old.csr -CA ca-old.crt -CAkey ca-old.key -days $DAYS -sha256 -out client-old.crt
openssl req -newkey rsa:2048 -sha256 -nodes -subj "/CN=kiali-client-new" -out client-new.csr -keyout client-new.key
openssl x509 -req -in client-new.csr -CA ca-new.crt -CAkey ca-new.key -days $DAYS -sha256 -out client-new.crt

# Server certs for the grafana-echo nginx (one per CA generation), with the
# in-cluster SANs the scenario connects to.
cat > server-ext.cnf <<'EOF'
subjectAltName=DNS:grafana-echo,DNS:grafana-echo.istio-system,DNS:grafana-echo.istio-system.svc,DNS:grafana-echo.istio-system.svc.cluster.local
EOF
openssl req -newkey rsa:2048 -sha256 -nodes -subj "/CN=grafana-echo" -out server-old.csr -keyout server-old.key
openssl x509 -req -in server-old.csr -CA ca-old.crt -CAkey ca-old.key -days $DAYS -sha256 -extfile server-ext.cnf -out server-old.crt
openssl req -newkey rsa:2048 -sha256 -nodes -subj "/CN=grafana-echo" -out server-new.csr -keyout server-new.key
openssl x509 -req -in server-new.csr -CA ca-new.crt -CAkey ca-new.key -days $DAYS -sha256 -extfile server-ext.cnf -out server-new.crt

rm -f server-ext.cnf *.csr
```
