# -----------------------------------------------------------------------------
# Cloudflare Email Routing (inbound forwarding for @notifdex.com)
# -----------------------------------------------------------------------------
# Enables Email Routing on the canonical zone, configures Cloudflare-managed
# MX and apex SPF DNS records, registers the private destination mailbox,
# forwards explicit public aliases, disables catch-all so unknown recipients
# receive an SMTP 550 bounce, and publishes a monitor-only DMARC record.

resource "cloudflare_email_routing_settings" "zone" {
  count = var.enable_email_routing ? 1 : 0

  zone_id = var.zone_id
}

# Provisions Cloudflare's required MX records and single apex SPF TXT record
# (v=spf1 include:_spf.mx.cloudflare.net ~all). Do not add a second apex SPF
# TXT record elsewhere in this zone. Omit `name` when targeting the zone apex:
# Cloudflare's Email Routing DNS API only accepts `name` for subdomains.
resource "cloudflare_email_routing_dns" "apex" {
  count = var.enable_email_routing ? 1 : 0

  zone_id = var.zone_id

  depends_on = [cloudflare_email_routing_settings.zone]
}

# Registers the private destination mailbox at the account level. After the
# first apply, click Cloudflare's verification email before testing delivery.
resource "cloudflare_email_routing_address" "destination" {
  count = var.enable_email_routing ? 1 : 0

  account_id = var.cloudflare_account_id
  email      = var.email_routing_destination
}

resource "cloudflare_email_routing_rule" "aliases" {
  for_each = var.enable_email_routing ? var.email_routing_aliases : toset([])

  zone_id = var.zone_id
  name    = "Forward ${each.value}@${var.canonical_domain}"
  enabled = true

  matchers = [
    {
      type  = "literal"
      field = "to"
      value = "${each.value}@${var.canonical_domain}"
    }
  ]

  actions = [
    {
      type  = "forward"
      value = [cloudflare_email_routing_address.destination[0].email]
    }
  ]

  depends_on = [cloudflare_email_routing_dns.apex]
}

# Keep catch-all explicitly disabled so mail to unknown @notifdex.com
# recipients is rejected with an SMTP 550 bounce instead of silently forwarded
# or dropped.
resource "cloudflare_email_routing_catch_all" "disabled" {
  count = var.enable_email_routing ? 1 : 0

  zone_id = var.zone_id
  name    = "Catch-all disabled (reject unknown recipients with SMTP 550)"
  enabled = false

  matchers = [
    {
      type = "all"
    }
  ]

  actions = [
    {
      type = "drop"
    }
  ]

  depends_on = [cloudflare_email_routing_dns.apex]
}

# Monitor-only DMARC record (p=none). Outbound replies sent via Gmail
# "Send mail as" through smtp.gmail.com are DKIM-signed by gmail.com rather
# than notifdex.com, so p=quarantine or p=reject would harm deliverability.
resource "cloudflare_dns_record" "dmarc" {
  count = var.enable_email_routing ? 1 : 0

  zone_id = var.zone_id
  name    = "_dmarc.${var.canonical_domain}"
  type    = "TXT"
  content = "v=DMARC1; p=none;"
  ttl     = 1
  proxied = false
  comment = "Managed by OpenTofu (infra/cloudflare): monitor-only DMARC (p=none) for Gmail Send mail as"
}
