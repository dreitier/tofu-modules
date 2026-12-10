# Kyverno policies (CRs) – the engine and its CRDs come from security/kyverno (modules/kyverno).
#
# - Pod Security Standards from the upstream kyverno-policies chart (CEL ValidatingPolicies, baseline + restricted)
# - own ValidatingPolicies (customPolicies of the same chart): no :latest/untagged images, resource requests,
#   cert-manager Certificates with ECDSA P-384 keys
#
# - PolicyExceptions (input policy_exceptions) in the Kyverno namespace – modules/kyverno accepts them only there
#
# Everything starts in Audit with failurePolicy Ignore: violations only end up in PolicyReports, nothing is
# blocked and a Kyverno outage never blocks pod creation. Switch single policies to Enforce via
# `enforce_policies` once their reports are clean (exceptions first). See docs/kyverno.md.

locals {
  # Same exclusion for the upstream and the own policies. CEL matchConditions (no wildcards in namespaceSelector).
  exclude_condition = {
    name = "exclude-system-namespaces"
    expression = format("!(request.namespace in [%s]) && !(%s)",
      join(", ", [for ns in var.excluded_namespaces : "'${ns}'"]),
      join(" || ", concat(["false"], [for p in var.excluded_namespace_prefixes : "request.namespace.startsWith('${p}')"])),
    )
  }

  pod_rules = [{
    apiGroups   = [""]
    apiVersions = ["v1"]
    operations  = ["CREATE", "UPDATE"]
    resources   = ["pods"]
  }]

  certificate_rules = [{
    apiGroups   = ["cert-manager.io"]
    apiVersions = ["v1"]
    operations  = ["CREATE", "UPDATE"]
    resources   = ["certificates"]
  }]

  # All containers of a pod (regular, init, ephemeral)
  containers_variable = {
    name       = "containers"
    expression = "object.spec.containers + object.spec.?initContainers.orValue([]) + object.spec.?ephemeralContainers.orValue([])"
  }

  custom_policies = {
    disallow-latest-tag = {
      title       = "Disallow latest tag"
      category    = "Best Practices"
      severity    = "medium"
      description = "Images must be pinned to a tag other than latest (or a digest); an untagged image resolves to latest."
      variables   = [local.containers_variable]
      validations = [{
        # Tag present: a ':' after the last '/' (a registry port alone is no tag); digest-pinned images are fine
        expression = "variables.containers.all(c, c.image.contains('@') || (c.image.lastIndexOf(':') > c.image.lastIndexOf('/') && !c.image.endsWith(':latest')))"
        message    = "Images must use a pinned tag other than latest or a digest."
      }]
    }

    require-requests-limits = {
      title       = "Require resource requests and memory limit"
      category    = "Best Practices"
      severity    = "medium"
      description = "Every container needs CPU and memory requests and a memory limit (no CPU limit required)."
      variables   = [{ name = "containers", expression = "object.spec.containers + object.spec.?initContainers.orValue([])" }]
      validations = [{
        expression = "variables.containers.all(c, has(c.resources) && has(c.resources.requests) && 'cpu' in c.resources.requests && 'memory' in c.resources.requests && has(c.resources.limits) && 'memory' in c.resources.limits)"
        message    = "Containers need resources.requests.cpu, resources.requests.memory and resources.limits.memory."
      }]
    }

    # Without spec.privateKey cert-manager generates RSA-2048. The tofu-modules set ECDSA/384 explicitly (input
    # private_key, ingress-shim annotations for Ingresses); this policy finds Certificates from other sources.
    require-ecdsa-p384-certificates = {
      title       = "Require ECDSA P-384 certificate keys"
      category    = "Security"
      severity    = "medium"
      subject     = "Certificate"
      description = "cert-manager Certificates must request an ECDSA P-384 key (spec.privateKey.algorithm ECDSA, size 384)."
      rules       = local.certificate_rules
      variables   = []
      validations = [{
        expression = "object.spec.?privateKey.?algorithm.orValue('') == 'ECDSA' && object.spec.?privateKey.?size.orValue(0) == 384"
        message    = "Certificates need spec.privateKey.algorithm ECDSA and spec.privateKey.size 384 (Ingresses: annotations cert-manager.io/private-key-algorithm and cert-manager.io/private-key-size)."
      }]
    }
  }
}

resource "helm_release" "this" {
  name       = "kyverno-policies"
  namespace  = var.namespace
  repository = "oci://ghcr.io/kyverno/charts"
  chart      = "kyverno-policies"
  version    = var.chart_version

  values = [yamlencode({
    # restricted = all baseline + restricted PSS policies; the category annotation tells them apart in the reports
    podSecurityStandard = var.pod_security_standard
    podSecuritySeverity = "medium"

    validationFailureAction         = "Audit"
    validationFailureActionByPolicy = { for p in var.enforce_policies : p => "Enforce" }
    failurePolicy                   = var.failure_policy

    vpolExclude = { matchConditions = [local.exclude_condition] }

    customPolicies = [for name, p in local.custom_policies : {
      apiVersion = "policies.kyverno.io/v1"
      kind       = "ValidatingPolicy"
      metadata = {
        name = name
        annotations = {
          "policies.kyverno.io/title"       = p.title
          "policies.kyverno.io/category"    = p.category
          "policies.kyverno.io/severity"    = p.severity
          "policies.kyverno.io/subject"     = try(p.subject, "Pod")
          "policies.kyverno.io/description" = p.description
        }
      }
      spec = {
        failurePolicy     = var.failure_policy
        validationActions = contains(var.enforce_policies, name) ? ["Deny"] : ["Audit"]
        matchConstraints  = { resourceRules = try(p.rules, local.pod_rules) }
        matchConditions   = [local.exclude_condition]
        variables         = p.variables
        validations       = p.validations
      }
    }]
  })]
}

resource "kubernetes_manifest" "policy_exception" {
  for_each = var.policy_exceptions

  manifest = {
    apiVersion = "policies.kyverno.io/v1"
    kind       = "PolicyException"
    metadata = {
      name        = each.key
      namespace   = var.namespace
      annotations = { "policies.kyverno.io/description" = each.value.description }
    }
    spec = {
      policyRefs      = [for p in each.value.policies : { name = p, kind = each.value.policy_kind }]
      matchConditions = [{ name = each.key, expression = each.value.expression }]
    }
  }

  depends_on = [helm_release.this]
}
