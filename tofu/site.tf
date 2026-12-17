locals {
  site_project_name      = "kimanlab"
  site_production_branch = "main"
}

resource "cloudflare_pages_project" "site" {
  account_id        = var.account_id
  name              = local.site_project_name
  production_branch = local.site_production_branch
}

resource "cloudflare_pages_domain" "site" {
  account_id   = var.account_id
  project_name = cloudflare_pages_project.site.name
  name         = local.zone_name
}

resource "cloudflare_dns_record" "site" {
  zone_id = data.cloudflare_zone.homeserver.id
  name    = local.zone_name
  type    = "CNAME"
  content = cloudflare_pages_project.site.subdomain
  proxied = true
  ttl     = 1
}
