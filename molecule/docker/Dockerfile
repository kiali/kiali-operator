# Container image for running the Kiali molecule tests.
#
# This is built from current Fedora rather than the (unmaintained, last released
# Feb 2024) quay.io/ansible/creator-ee so that the test harness ships an OpenSSL
# that supports post-quantum ML-DSA signatures (OpenSSL >= 3.5). That is required
# by the openid-test molecule scenario, which drives an OIDC flow against a
# provider whose TLS certificate is signed with ML-DSA (OSSM-17295).
#
# Toolchain notes:
# - ansible-core 2.20.x is the version the operator base image is converging on.
#   The collections in requirements.yml are verified to install and load under it.
#   ansible-core < 2.19 does not support the Python version of current Fedora
#   releases, so the previously shipped 2.15.x is not an option.
# - molecule/molecule-plugins/ansible-compat are pinned to a verified combination.
# - git is required by ansible-galaxy because requirements.yml sources the
#   collections from GitHub.
FROM registry.fedoraproject.org/fedora:44

RUN dnf install -y python3-pip git openssl curl && dnf clean all

RUN pip install --no-cache-dir \
    ansible-core==2.20.12 \
    molecule==26.12.0 \
    molecule-plugins==26.11.0 \
    ansible-compat==26.11.1 \
    jmespath \
    kubernetes

COPY requirements.yml /tmp/requirements.yml
RUN ansible-galaxy collection install -r /tmp/requirements.yml -p /usr/share/ansible/collections \
 && rm /tmp/requirements.yml

RUN curl -L https://raw.githubusercontent.com/helm/helm/master/scripts/get-helm-3 | VERIFY_CHECKSUM=false bash && helm version
