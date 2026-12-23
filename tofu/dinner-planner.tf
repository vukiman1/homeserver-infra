resource "cloudflare_r2_bucket" "dinner_planner" {
  account_id = var.account_id
  name       = "dinner-planner"
  location   = "APAC"

  lifecycle {
    prevent_destroy = true
  }
}
