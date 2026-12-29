# the login methods are configured by hand in the dashboard
data "cloudflare_zero_trust_access_identity_providers" "configured" {
  account_id = var.account_id
}

locals {
  login_method_types = ["google", "onetimepin"]
  login_methods = [
    for provider in data.cloudflare_zero_trust_access_identity_providers.configured.result : provider
    if contains(local.login_method_types, provider.type)
  ]
}

resource "cloudflare_zero_trust_access_policy" "allowed_emails" {
  count = length(local.private) > 0 ? 1 : 0

  account_id = var.account_id
  name       = "homeserver-allowed-emails"
  decision   = "allow"
  include    = [for email in split(",", var.access_allowed_emails) : { email = { email = trimspace(email) } }]
}

resource "cloudflare_zero_trust_access_application" "app" {
  for_each = local.private

  account_id                = var.account_id
  name                      = each.key
  domain                    = each.value
  type                      = "self_hosted"
  session_duration          = "24h"
  allowed_idps              = local.login_methods[*].id
  auto_redirect_to_identity = false
  policies                  = [{ id = cloudflare_zero_trust_access_policy.allowed_emails[0].id, precedence = 1 }]

  lifecycle {
    precondition {
      condition     = sort(local.login_methods[*].type) == sort(local.login_method_types)
      error_message = "Google and One-time PIN must each be configured exactly once in Cloudflare Zero Trust."
    }
  }

  depends_on = [terraform_data.apps_guard]
}

# Access picks the application with the most specific path, so only these paths skip the login of their app
resource "cloudflare_zero_trust_access_policy" "open" {
  count = length(local.open_paths) > 0 ? 1 : 0

  account_id = var.account_id
  name       = "homeserver-open-paths"
  decision   = "bypass"
  include    = [{ everyone = {} }]
}

resource "cloudflare_zero_trust_access_application" "open_path" {
  for_each = local.open_paths

  account_id = var.account_id
  name       = each.key
  domain     = each.value
  type       = "self_hosted"
  policies   = [{ id = cloudflare_zero_trust_access_policy.open[0].id, precedence = 1 }]

  # a new path must not open before the app around it is protected
  depends_on = [terraform_data.apps_guard, cloudflare_zero_trust_access_application.app]
}
