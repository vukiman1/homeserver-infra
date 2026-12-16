data "cloudflare_zones" "account" {
  account = {
    id = var.account_id
  }
}

locals {
  zone_ids = { for zone in data.cloudflare_zones.account.result : zone.name => zone.id }
  # sorted by length, so a delegated subdomain zone wins over its parent
  zone_candidates = {
    for name, expose in local.exposed : name => sort([
      for zone in keys(local.zone_ids) : format("%03d %s", length(zone), zone)
      if expose.hostname == zone || endswith(expose.hostname, ".${zone}")
    ])
  }
  app_zone = {
    for name, candidates in local.zone_candidates :
    name => length(candidates) > 0 ? split(" ", candidates[length(candidates) - 1])[1] : null
  }
}

resource "cloudflare_dns_record" "app" {
  for_each = local.exposed

  zone_id = local.zone_ids[local.app_zone[each.key]]
  name    = each.value.hostname
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.homeserver.id}.cfargotunnel.com"
  proxied = true
  ttl     = 1

  depends_on = [terraform_data.apps_guard, cloudflare_zero_trust_access_application.app]
}
