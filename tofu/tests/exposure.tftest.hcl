mock_provider "cloudflare" {
  mock_data "cloudflare_zones" {
    defaults = {
      result = [
        { id = "lab-zone-id", name = "kimanlab.online", account = null, activated_on = null, cname_suffix = null, created_on = null, development_mode = null, meta = null, modified_on = null, name_servers = null, original_dnshost = null, original_name_servers = null, original_registrar = null, owner = null, paused = null, permissions = null, plan = null, status = null, tenant = null, tenant_unit = null, type = null, vanity_name_servers = null, verification_key = null },
        { id = "shop-zone-id", name = "shop.example", account = null, activated_on = null, cname_suffix = null, created_on = null, development_mode = null, meta = null, modified_on = null, name_servers = null, original_dnshost = null, original_name_servers = null, original_registrar = null, owner = null, paused = null, permissions = null, plan = null, status = null, tenant = null, tenant_unit = null, type = null, vanity_name_servers = null, verification_key = null },
        { id = "eu-shop-zone-id", name = "eu.shop.example", account = null, activated_on = null, cname_suffix = null, created_on = null, development_mode = null, meta = null, modified_on = null, name_servers = null, original_dnshost = null, original_name_servers = null, original_registrar = null, owner = null, paused = null, permissions = null, plan = null, status = null, tenant = null, tenant_unit = null, type = null, vanity_name_servers = null, verification_key = null },
      ]
    }
  }

  mock_data "cloudflare_zero_trust_access_identity_providers" {
    defaults = {
      result = [
        { id = "otp-id", type = "onetimepin", name = "One-time PIN", config = null, read_only = null, saml_certificate_set = null, saml_certificate_set_id = null, scim_config = null },
        { id = "google-id", type = "google", name = "Google", config = null, read_only = null, saml_certificate_set = null, saml_certificate_set_id = null, scim_config = null },
        { id = "github-id", type = "github", name = "GitHub", config = null, read_only = null, saml_certificate_set = null, saml_certificate_set_id = null, scim_config = null },
      ]
    }
  }
}

variables {
  account_id            = "00000000000000000000000000000000"
  state_passphrase      = "test-only-passphrase-not-a-secret"
  access_allowed_emails = "owner@example.com"
}

run "no_expose_creates_no_dns_or_access" {
  command = plan
  variables {
    apps_file = "tests/fixtures/no-expose.yaml"
  }
  assert {
    condition     = length(cloudflare_dns_record.app) == 0
    error_message = "an app without expose must not get a DNS record"
  }
  assert {
    condition     = length(cloudflare_zero_trust_access_application.app) == 0
    error_message = "an app without expose must not get an Access application"
  }
}

run "access_defaults_to_private" {
  command = plan
  variables {
    apps_file = "tests/fixtures/default-access.yaml"
  }
  assert {
    condition     = cloudflare_zero_trust_access_application.app["blog"].domain == "blog.kimanlab.online"
    error_message = "an expose without access must be protected by Access"
  }
}

run "public_has_dns_without_access" {
  command = plan
  variables {
    apps_file = "tests/fixtures/public.yaml"
  }
  assert {
    condition     = length(cloudflare_dns_record.app) == 1
    error_message = "a public app needs a DNS record"
  }
  assert {
    condition     = length(cloudflare_zero_trust_access_application.app) == 0
    error_message = "a public app must not get an Access application"
  }
}

run "private_path_protects_only_that_path" {
  command = plan
  variables {
    apps_file = "tests/fixtures/private-path.yaml"
  }
  assert {
    condition     = cloudflare_zero_trust_access_application.app["blog"].domain == "blog.kimanlab.online/dashboard"
    error_message = "Access must cover the private path of a public app"
  }
  assert {
    condition     = length(cloudflare_zero_trust_access_policy.allowed_emails) == 1
    error_message = "the private path must be limited to the allowed emails"
  }
}

run "private_path_on_private_app_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/private-path-on-private-app.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}

run "null_private_path_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/null-private-path.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}

run "only_listed_emails_are_allowed" {
  command = plan
  variables {
    apps_file             = "tests/fixtures/default-access.yaml"
    access_allowed_emails = "a@example.com, b@example.com"
  }
  assert {
    condition     = toset([for rule in cloudflare_zero_trust_access_policy.allowed_emails[0].include : rule.email.email]) == toset(["a@example.com", "b@example.com"])
    error_message = "the policy must include exactly the configured emails"
  }
}

run "empty_email_list_fails" {
  command = plan
  variables {
    apps_file             = "tests/fixtures/default-access.yaml"
    access_allowed_emails = ""
  }
  expect_failures = [var.access_allowed_emails]
}

run "unknown_access_value_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/unknown-access.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}

run "null_access_value_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/null-access.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}

run "apex_hostname_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/apex-hostname.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}

run "unknown_expose_key_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/unknown-expose-key.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}

run "unknown_app_key_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/unknown-app-key.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}

run "ingress_ends_with_404" {
  command = plan
  variables {
    apps_file = "tests/fixtures/default-access.yaml"
  }
  assert {
    condition     = cloudflare_zero_trust_tunnel_cloudflared_config.homeserver.config.ingress[0].service == "http://blog:80"
    error_message = "the exposed app must be routed to its service"
  }
  assert {
    condition     = cloudflare_zero_trust_tunnel_cloudflared_config.homeserver.config.ingress[length(cloudflare_zero_trust_tunnel_cloudflared_config.homeserver.config.ingress) - 1].service == "http_status:404"
    error_message = "the last ingress rule must reject unknown hostnames"
  }
}

run "private_apps_allow_google_and_email_code_login_only" {
  command = plan
  variables {
    apps_file = "tests/fixtures/default-access.yaml"
  }
  assert {
    condition     = toset(cloudflare_zero_trust_access_application.app["blog"].allowed_idps) == toset(["google-id", "otp-id"])
    error_message = "private apps must accept Google and the emailed code only"
  }
  assert {
    condition     = cloudflare_zero_trust_access_application.app["blog"].auto_redirect_to_identity == false
    error_message = "visitors must be able to choose a login method"
  }
}

run "missing_google_login_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/default-access.yaml"
  }
  override_data {
    target = data.cloudflare_zero_trust_access_identity_providers.configured
    values = {
      result = [{ id = "otp-id", type = "onetimepin", name = "One-time PIN", config = null, read_only = null, saml_certificate_set = null, saml_certificate_set_id = null, scim_config = null }]
    }
  }
  expect_failures = [cloudflare_zero_trust_access_application.app]
}

run "missing_email_code_login_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/default-access.yaml"
  }
  override_data {
    target = data.cloudflare_zero_trust_access_identity_providers.configured
    values = {
      result = [{ id = "google-id", type = "google", name = "Google", config = null, read_only = null, saml_certificate_set = null, saml_certificate_set_id = null, scim_config = null }]
    }
  }
  expect_failures = [cloudflare_zero_trust_access_application.app]
}

run "hostname_gets_the_zone_it_belongs_to" {
  command = plan
  variables {
    apps_file = "tests/fixtures/several-zones.yaml"
  }
  assert {
    condition     = cloudflare_dns_record.app["blog"].zone_id == "lab-zone-id"
    error_message = "a kimanlab.online hostname must be created in that zone"
  }
  assert {
    condition     = cloudflare_dns_record.app["shop"].zone_id == "shop-zone-id"
    error_message = "a hostname of another zone must be created in that zone"
  }
  assert {
    condition     = cloudflare_dns_record.app["eu-shop"].zone_id == "eu-shop-zone-id"
    error_message = "the most specific zone must win"
  }
  assert {
    condition     = cloudflare_dns_record.app["apex"].zone_id == "shop-zone-id"
    error_message = "a zone apex must be created in its own zone"
  }
}

run "hostname_outside_the_account_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/unknown-zone.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}

run "released_app_is_exposed_like_any_other" {
  command = plan
  variables {
    apps_file = "tests/fixtures/released.yaml"
  }
  assert {
    condition     = cloudflare_zero_trust_tunnel_cloudflared_config.homeserver.config.ingress[0].service == "http://shop-api:3000"
    error_message = "a released app must be routed like any other"
  }
  assert {
    condition     = length(cloudflare_zero_trust_access_application.app) == 0
    error_message = "a public released app must not get an Access application"
  }
}

run "open_paths_skip_the_login_only_there" {
  command = plan
  variables {
    apps_file = "tests/fixtures/open-paths.yaml"
  }
  assert {
    condition     = cloudflare_zero_trust_access_application.app["blog"].domain == "blog.kimanlab.online"
    error_message = "the rest of the app must stay behind the login"
  }
  assert {
    condition     = [for app in values(cloudflare_zero_trust_access_application.open_path) : app.domain] == ["blog.kimanlab.online/api/hook"]
    error_message = "only the listed path may skip the login"
  }
  assert {
    condition     = cloudflare_zero_trust_access_policy.open[0].decision == "bypass"
    error_message = "an open path must bypass the login"
  }
}

run "nothing_skips_the_login_by_default" {
  command = plan
  variables {
    apps_file = "tests/fixtures/default-access.yaml"
  }
  assert {
    condition     = length(cloudflare_zero_trust_access_application.open_path) == 0 && length(cloudflare_zero_trust_access_policy.open) == 0
    error_message = "an app without open_paths must have none"
  }
}

run "too_wide_open_path_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/open-paths-too-wide.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}

run "open_paths_on_public_app_fails" {
  command = plan
  variables {
    apps_file = "tests/fixtures/open-paths-on-public-app.yaml"
  }
  expect_failures = [terraform_data.apps_guard]
}
