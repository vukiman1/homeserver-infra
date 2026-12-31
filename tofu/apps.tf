locals {
  app_keys      = ["name", "data", "data_files", "backup", "env", "expose", "release", "databases"]
  expose_keys   = ["hostname", "service", "access", "private_path", "open_paths"]
  access_values = ["private", "public"]

  apps    = yamldecode(file(var.apps_file)).apps
  exposed = { for app in local.apps : app.name => app.expose if contains(keys(app), "expose") }
  # anything that is not explicitly public stays behind Access
  private = {
    for name, expose in local.exposed : name => try("${expose.hostname}${expose.private_path}", expose.hostname)
    if try(expose.access, "private") != "public" || contains(keys(expose), "private_path")
  }
  # paths of a private app that skip the login because the app checks a token there itself
  open_paths = merge([
    for name, expose in local.exposed : {
      for path in try(tolist(expose.open_paths), []) : "${name}${path}" => "${expose.hostname}${path}"
    }
  ]...)
}

resource "terraform_data" "apps_guard" {
  lifecycle {
    precondition {
      condition     = alltrue([for app in local.apps : length(setsubtract(keys(app), local.app_keys)) == 0])
      error_message = "apps.yaml has an unknown app key."
    }
    precondition {
      condition     = alltrue([for expose in values(local.exposed) : length(setsubtract(keys(expose), local.expose_keys)) == 0])
      error_message = "apps.yaml has an unknown expose key."
    }
    precondition {
      condition = alltrue([
        for expose in values(local.exposed) :
        contains(keys(expose), "access") ? contains(local.access_values, coalesce(expose.access, "unset")) : true
      ])
      error_message = "apps.yaml access must be exactly \"private\" or \"public\"."
    }
    precondition {
      condition = alltrue([
        for expose in values(local.exposed) :
        try(expose.access, "private") == "public" && can(regex("^(/[a-z0-9_-]+)+$", expose.private_path))
        if contains(keys(expose), "private_path")
      ])
      error_message = "apps.yaml private_path must look like /admin and only applies to a public app."
    }
    precondition {
      condition = alltrue([
        for expose in values(local.exposed) :
        try(expose.access, "private") == "private" && try(alltrue([for path in expose.open_paths : can(regex("^(/join|/new|(/[a-z0-9_.-]+){2,})$", path))]), false)
        if contains(keys(expose), "open_paths")
      ])
      error_message = "apps.yaml open_paths must list paths at least two levels deep, like /api/hook, or be /join or /new, and only applies to a private app."
    }
    precondition {
      condition     = alltrue([for expose in values(local.exposed) : expose.hostname != local.site_hostname])
      error_message = "apps.yaml hostname ${local.site_hostname} is taken by the landing page; use a subdomain."
    }
    precondition {
      condition     = alltrue([for name, zone in local.app_zone : zone != null])
      error_message = "Every exposed hostname must belong to a zone of the Cloudflare account: ${join(", ", [for name, zone in local.app_zone : local.exposed[name].hostname if zone == null])}."
    }
  }
}
