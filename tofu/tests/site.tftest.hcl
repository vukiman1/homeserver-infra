mock_provider "cloudflare" {
  mock_data "cloudflare_zones" {
    defaults = {
      result = [
        { id = "lab-zone-id", name = "kimanlab.online", account = null, activated_on = null, cname_suffix = null, created_on = null, development_mode = null, meta = null, modified_on = null, name_servers = null, original_dnshost = null, original_name_servers = null, original_registrar = null, owner = null, paused = null, permissions = null, plan = null, status = null, tenant = null, tenant_unit = null, type = null, vanity_name_servers = null, verification_key = null },
      ]
    }
  }

  mock_data "cloudflare_zero_trust_access_identity_providers" {
    defaults = {
      result = [
        { id = "otp-id", type = "onetimepin", name = "One-time PIN", config = null, read_only = null, saml_certificate_set = null, saml_certificate_set_id = null, scim_config = null },
        { id = "google-id", type = "google", name = "Google", config = null, read_only = null, saml_certificate_set = null, saml_certificate_set_id = null, scim_config = null },
      ]
    }
  }
}

override_resource {
  target = cloudflare_pages_project.site
  values = {
    subdomain = "kimanlab.pages.dev"
  }
}

variables {
  account_id            = "00000000000000000000000000000000"
  state_passphrase      = "test-only-passphrase-not-a-secret"
  access_allowed_emails = "owner@example.com"
  apps_file             = "tests/fixtures/no-expose.yaml"
}

run "site_is_served_on_the_apex_domain" {
  command = plan
  assert {
    condition     = cloudflare_pages_domain.site.name == "kimanlab.online"
    error_message = "the Pages project must be attached to the apex domain"
  }
  assert {
    condition     = cloudflare_pages_domain.site.project_name == cloudflare_pages_project.site.name
    error_message = "the apex domain must be attached to the site project"
  }
}

run "apex_record_points_at_the_pages_project" {
  command = plan
  assert {
    condition     = cloudflare_dns_record.site.name == "kimanlab.online"
    error_message = "the site record must be on the apex domain"
  }
  assert {
    condition     = cloudflare_dns_record.site.content == "kimanlab.pages.dev"
    error_message = "the apex record must point at the Pages project subdomain"
  }
  assert {
    condition     = cloudflare_dns_record.site.proxied
    error_message = "the apex record must be proxied"
  }
}

run "site_deploys_from_main" {
  command = plan
  assert {
    condition     = cloudflare_pages_project.site.production_branch == "main"
    error_message = "production deployments must come from main"
  }
}
