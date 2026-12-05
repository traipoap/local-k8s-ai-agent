package main

import future.keywords.contains
import future.keywords.if

# Policy-as-code rules evaluated by conftest in CI against the rendered
# kustomize output (see .github/workflows/build-and-push.yml -> policy job).
#
# Currently run in WARN mode (--on-fail warn) so existing findings are visible
# without blocking CD. Flip to --on-fail fail once the findings are addressed.

# 1. No privileged containers
deny contains msg if {
    input.kind == "Deployment"
    some i
    container := input.spec.template.spec.containers[i]
    container.securityContext.privileged == true
    msg := sprintf("privileged container %v in %v/%v", [container.name, input.metadata.namespace, input.metadata.name])
}

# 2. No :latest tags (immutable tags only)
deny contains msg if {
    input.kind == "Deployment"
    some i
    container := input.spec.template.spec.containers[i]
    endswith(container.image, ":latest")
    msg := sprintf("latest tag used by container %v in %v/%v", [container.name, input.metadata.namespace, input.metadata.name])
}

# 3. Every container must have resource limits
deny contains msg if {
    input.kind == "Deployment"
    some i
    container := input.spec.template.spec.containers[i]
    not container.resources.limits
    msg := sprintf("container %v in %v/%v has no resource limits", [container.name, input.metadata.namespace, input.metadata.name])
}

# 4. Deployments must run as non-root
deny contains msg if {
    input.kind == "Deployment"
    not input.spec.template.spec.securityContext.runAsNonRoot
    not input.spec.template.spec.securityContext.runAsUser
    msg := sprintf("deployment %v/%v does not run as non-root", [input.metadata.namespace, input.metadata.name])
}
