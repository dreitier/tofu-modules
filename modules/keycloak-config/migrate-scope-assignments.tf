# One-off migration (keycloak provider 5.11: keycloak_openid/saml_client_default_scopes are deprecated) to
# keycloak_client_scope_assignments without detaching any scope: the old resources leave the state without a
# delete, the new ones are imported (an import shows the current assignments in the plan; a create would remove
# unlisted ones silently). Remove this file in the next release once the migration is applied – on a fresh
# build the import IDs would be unknown.

removed {
  from = keycloak_openid_client_default_scopes.this
  lifecycle {
    destroy = false
  }
}

removed {
  from = keycloak_openid_client_default_scopes.netbird
  lifecycle {
    destroy = false
  }
}

removed {
  from = keycloak_openid_client_default_scopes.tofu
  lifecycle {
    destroy = false
  }
}

removed {
  from = keycloak_saml_client_default_scopes.this
  lifecycle {
    destroy = false
  }
}

import {
  for_each = var.clients
  to       = keycloak_client_scope_assignments.this[each.key]
  id       = "client/${keycloak_realm.this.id}/${keycloak_openid_client.this[each.key].id}"
}

import {
  for_each = toset([for c in keycloak_openid_client.netbird : c.id])
  to       = keycloak_client_scope_assignments.netbird[0]
  id       = "client/${keycloak_realm.this.id}/${each.value}"
}

import {
  to = keycloak_client_scope_assignments.tofu
  id = "client/master/${keycloak_openid_client.tofu.id}"
}

import {
  for_each = var.saml_clients
  to       = keycloak_client_scope_assignments.saml[each.key]
  id       = "client/${keycloak_realm.this.id}/${keycloak_saml_client.this[each.key].id}"
}
