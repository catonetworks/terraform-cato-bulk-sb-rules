# terraform-cato-bulk-sb-rules
#
# Bulk-manages the Cato Socket Bypass (socketBypass) policy from one JSON
# export produced by `catocli export sb_rules`:
#   sections[] / rules[] / rules_in_sections[] - flat policy, no sub-policies.
# cato_bulk_socket_bypass_move_rule applies ordering and republishes.
# Rule fields: action (egress port + event), site scope, source/destination selectors (incl. vlan), simple/custom services, nested exceptions.

locals {
  sb_json = jsondecode(file("${var.sb_rules_json_file_path}"))
  sb      = local.sb_json.data.policy.socketBypass.policy

  sections_data_raw      = try(local.sb.sections, [])
  rules_data_raw         = try(local.sb.rules, [])
  rules_in_sections_data = try(local.sb.rules_in_sections, [])

  _sections_base = {
    for s in local.sections_data_raw : s.section_name => s
  }

  # Section reconciliation: a main-policy/sectionless rule with section_name ""
  # must still land in a real section (the published cato_bulk_*_move_rule looks
  # "" up as a section name and fails "section '' not found"). Resolve each rule's
  # section: rules_in_sections.section_name -> the rule's own rule.section.name ->
  # a synthesized default section (materialized only when some rule resolves to it).
  _default_section_name = "Default Section"
  _rule_section_by_name = {
    for rw in local.rules_data_raw : rw.rule.name => trimspace(try(rw.rule.section.name, ""))
  }
  _resolved_section_name = {
    for row in local.rules_in_sections_data : row.rule_name => (
      trimspace(try(row.section_name, "")) != "" ? trimspace(row.section_name) : (
        try(local._rule_section_by_name[row.rule_name], "") != "" ? local._rule_section_by_name[row.rule_name] : local._default_section_name
      )
    )
  }
  _default_section_used = contains(values(local._resolved_section_name), local._default_section_name)
  _max_section_index    = length(local.sections_data_raw) > 0 ? max([for s in local.sections_data_raw : tonumber(s.section_index)]...) : 0

  sections_data = merge(
    local._sections_base,
    local._default_section_used && !contains(keys(local._sections_base), local._default_section_name) ? {
      (local._default_section_name) = { section_name = local._default_section_name, section_index = local._max_section_index + 1 }
    } : {}
  )

  rules_by_name = {
    for rw in local.rules_data_raw : rw.rule.name => rw
  }

  move_section_data = {
    for name, s in local.sections_data : name => {
      section_index = s.section_index
    }
  }

  move_rule_data = {
    for row in local.rules_in_sections_data :
    row.rule_name => {
      index_in_section = row.index_in_section
      section_name     = local._resolved_section_name[row.rule_name]
    }
    if contains(keys(local.sections_data), local._resolved_section_name[row.rule_name])
  }

  unordered_rules_data = [
    for row in local.rules_in_sections_data : row
    if !contains(keys(local.move_rule_data), try(row.rule_name, ""))
  ]

  rule_bodies = {
    for name, rw in local.rules_by_name : name => merge(
      {
        name    = rw.rule.name
        enabled = try(rw.rule.enabled, true)
      },
      try(rw.rule.description, "") != "" ? { description = rw.rule.description } : {},
      try(rw.rule.action, null) != null ? {
        action = {
          port = try(rw.rule.action.port, "AUTOMATIC")
          # Nested event { enabled } to match the cato_socket_bypass_rule schema
          # (schemaResourceRuleActionEvent). A flat event_enabled does not conform
          # -> "attribute action: attribute event is required".
          event = {
            enabled = try(rw.rule.action.event.enabled, false)
          }
        }
      } : {},
      merge(
        try(length(rw.rule.site.site), 0) > 0 || try(length(rw.rule.site.group), 0) > 0 ? {
          site = merge(
            try(length(rw.rule.site.site), 0) > 0 ? { site = [for x in rw.rule.site.site : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.site.group), 0) > 0 ? { group = [for x in rw.rule.site.group : can(x.name) ? { name = x.name } : { id = x.id }] } : {}
          )
        } : {},
        anytrue([
          try(length(rw.rule.source.floatingSubnet), 0) > 0,
          try(length(rw.rule.source.globalIpRange), 0) > 0,
          try(length(rw.rule.source.group), 0) > 0,
          try(length(rw.rule.source.host), 0) > 0,
          try(length(rw.rule.source.ip), 0) > 0,
          try(length(rw.rule.source.ipRange), 0) > 0,
          try(length(rw.rule.source.networkInterface), 0) > 0,
          try(length(rw.rule.source.siteNetworkSubnet), 0) > 0,
          try(length(rw.rule.source.subnet), 0) > 0,
          try(length(rw.rule.source.vlan), 0) > 0,
          ]) ? {
          source = merge(
            try(length(rw.rule.source.floatingSubnet), 0) > 0 ? { floating_subnet = [for x in rw.rule.source.floatingSubnet : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.source.globalIpRange), 0) > 0 ? { global_ip_range = [for x in rw.rule.source.globalIpRange : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.source.group), 0) > 0 ? { group = [for x in rw.rule.source.group : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.source.host), 0) > 0 ? { host = [for x in rw.rule.source.host : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.source.ip), 0) > 0 ? { ip = rw.rule.source.ip } : {},
            try(length(rw.rule.source.ipRange), 0) > 0 ? { ip_range = [for r in rw.rule.source.ipRange : { from = r.from, to = r.to }] } : {},
            try(length(rw.rule.source.networkInterface), 0) > 0 ? { network_interface = [for x in rw.rule.source.networkInterface : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.source.siteNetworkSubnet), 0) > 0 ? { site_network_subnet = [for x in rw.rule.source.siteNetworkSubnet : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.source.subnet), 0) > 0 ? { subnet = rw.rule.source.subnet } : {},
            try(length(rw.rule.source.vlan), 0) > 0 ? { vlan = rw.rule.source.vlan } : {}
          )
        } : {},
        anytrue([
          try(length(rw.rule.destination.application), 0) > 0,
          try(length(rw.rule.destination.customApp), 0) > 0,
          try(length(rw.rule.destination.domain), 0) > 0,
          try(length(rw.rule.destination.fqdn), 0) > 0,
          try(length(rw.rule.destination.globalIpRange), 0) > 0,
          try(length(rw.rule.destination.ip), 0) > 0,
          try(length(rw.rule.destination.ipRange), 0) > 0,
          try(length(rw.rule.destination.subnet), 0) > 0,
          ]) ? {
          destination = merge(
            try(length(rw.rule.destination.application), 0) > 0 ? { application = [for x in rw.rule.destination.application : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.destination.customApp), 0) > 0 ? { custom_app = [for x in rw.rule.destination.customApp : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.destination.domain), 0) > 0 ? { domain = rw.rule.destination.domain } : {},
            try(length(rw.rule.destination.fqdn), 0) > 0 ? { fqdn = rw.rule.destination.fqdn } : {},
            try(length(rw.rule.destination.globalIpRange), 0) > 0 ? { global_ip_range = [for x in rw.rule.destination.globalIpRange : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
            try(length(rw.rule.destination.ip), 0) > 0 ? { ip = rw.rule.destination.ip } : {},
            try(length(rw.rule.destination.ipRange), 0) > 0 ? { ip_range = [for r in rw.rule.destination.ipRange : { from = r.from, to = r.to }] } : {},
            try(length(rw.rule.destination.subnet), 0) > 0 ? { subnet = rw.rule.destination.subnet } : {}
          )
        } : {},
        try(length(rw.rule.service.simple), 0) > 0 || try(length(rw.rule.service.custom), 0) > 0 ? {
          service = merge(
            try(length(rw.rule.service.simple), 0) > 0 ? { simple = [for s in rw.rule.service.simple : { name = s.name }] } : {},
            try(length(rw.rule.service.custom), 0) > 0 ? {
              custom = [for c in rw.rule.service.custom : merge(
                { protocol = c.protocol },
                try(length(c.port), 0) > 0 ? { port = [for p in c.port : tostring(p)] } : {},
                try(c.portRange, null) != null ? { port_range = { from = tostring(c.portRange.from), to = tostring(c.portRange.to) } } : {}
              )]
            } : {}
          )
        } : {}
      ),
      try(length(rw.rule.exception), 0) > 0 ? {
        exception = [for ex in rw.rule.exception : merge(
          { name = ex.name },
          merge(
            try(length(ex.site.site), 0) > 0 || try(length(ex.site.group), 0) > 0 ? {
              site = merge(
                try(length(ex.site.site), 0) > 0 ? { site = [for x in ex.site.site : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.site.group), 0) > 0 ? { group = [for x in ex.site.group : can(x.name) ? { name = x.name } : { id = x.id }] } : {}
              )
            } : {},
            anytrue([
              try(length(ex.source.floatingSubnet), 0) > 0,
              try(length(ex.source.globalIpRange), 0) > 0,
              try(length(ex.source.group), 0) > 0,
              try(length(ex.source.host), 0) > 0,
              try(length(ex.source.ip), 0) > 0,
              try(length(ex.source.ipRange), 0) > 0,
              try(length(ex.source.networkInterface), 0) > 0,
              try(length(ex.source.siteNetworkSubnet), 0) > 0,
              try(length(ex.source.subnet), 0) > 0,
              try(length(ex.source.vlan), 0) > 0,
              ]) ? {
              source = merge(
                try(length(ex.source.floatingSubnet), 0) > 0 ? { floating_subnet = [for x in ex.source.floatingSubnet : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.source.globalIpRange), 0) > 0 ? { global_ip_range = [for x in ex.source.globalIpRange : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.source.group), 0) > 0 ? { group = [for x in ex.source.group : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.source.host), 0) > 0 ? { host = [for x in ex.source.host : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.source.ip), 0) > 0 ? { ip = ex.source.ip } : {},
                try(length(ex.source.ipRange), 0) > 0 ? { ip_range = [for r in ex.source.ipRange : { from = r.from, to = r.to }] } : {},
                try(length(ex.source.networkInterface), 0) > 0 ? { network_interface = [for x in ex.source.networkInterface : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.source.siteNetworkSubnet), 0) > 0 ? { site_network_subnet = [for x in ex.source.siteNetworkSubnet : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.source.subnet), 0) > 0 ? { subnet = ex.source.subnet } : {},
                try(length(ex.source.vlan), 0) > 0 ? { vlan = ex.source.vlan } : {}
              )
            } : {},
            anytrue([
              try(length(ex.destination.application), 0) > 0,
              try(length(ex.destination.customApp), 0) > 0,
              try(length(ex.destination.domain), 0) > 0,
              try(length(ex.destination.fqdn), 0) > 0,
              try(length(ex.destination.globalIpRange), 0) > 0,
              try(length(ex.destination.ip), 0) > 0,
              try(length(ex.destination.ipRange), 0) > 0,
              try(length(ex.destination.subnet), 0) > 0,
              ]) ? {
              destination = merge(
                try(length(ex.destination.application), 0) > 0 ? { application = [for x in ex.destination.application : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.destination.customApp), 0) > 0 ? { custom_app = [for x in ex.destination.customApp : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.destination.domain), 0) > 0 ? { domain = ex.destination.domain } : {},
                try(length(ex.destination.fqdn), 0) > 0 ? { fqdn = ex.destination.fqdn } : {},
                try(length(ex.destination.globalIpRange), 0) > 0 ? { global_ip_range = [for x in ex.destination.globalIpRange : can(x.name) ? { name = x.name } : { id = x.id }] } : {},
                try(length(ex.destination.ip), 0) > 0 ? { ip = ex.destination.ip } : {},
                try(length(ex.destination.ipRange), 0) > 0 ? { ip_range = [for r in ex.destination.ipRange : { from = r.from, to = r.to }] } : {},
                try(length(ex.destination.subnet), 0) > 0 ? { subnet = ex.destination.subnet } : {}
              )
            } : {},
            try(length(ex.service.simple), 0) > 0 || try(length(ex.service.custom), 0) > 0 ? {
              service = merge(
                try(length(ex.service.simple), 0) > 0 ? { simple = [for s in ex.service.simple : { name = s.name }] } : {},
                try(length(ex.service.custom), 0) > 0 ? {
                  custom = [for c in ex.service.custom : merge(
                    { protocol = c.protocol },
                    try(length(c.port), 0) > 0 ? { port = [for p in c.port : tostring(p)] } : {},
                    try(c.portRange, null) != null ? { port_range = { from = tostring(c.portRange.from), to = tostring(c.portRange.to) } } : {}
                  )]
                } : {}
              )
            } : {}
          )
        )]
      } : {}
    )
  }
}

# Safety guard: fail planning if the decoded JSON has 0 rules, unless the
# caller explicitly opts in via allow_empty_policy. Protects against a
# truncated/wrong-tenant export silently destroying every live rule.
resource "terraform_data" "guard_empty_policy" {
  lifecycle {
    precondition {
      condition     = var.allow_empty_policy || length(local.rules_by_name) > 0
      error_message = "Policy JSON contains 0 rules. If intentional (greenfield/teardown), set allow_empty_policy = true. A truncated or wrong-tenant export would otherwise destroy the entire live policy."
    }
  }
}

# Optional account-level policy toggle.
resource "cato_socket_bypass_policy" "policy" {
  count   = var.policy_enabled == null ? 0 : 1
  enabled = var.policy_enabled
}

resource "cato_socket_bypass_section" "sections" {
  for_each = local.sections_data
  at = {
    position = "LAST_IN_POLICY"
  }
  section = {
    name = each.value.section_name
  }
}

resource "cato_socket_bypass_rule" "rules" {
  depends_on = [cato_socket_bypass_section.sections]
  for_each   = local.rules_by_name

  at = contains(keys(local.sections_data), each.value.rule.section.name) ? {
    position = "LAST_IN_SECTION"
    ref      = cato_socket_bypass_section.sections[each.value.rule.section.name].id
    } : {
    position = "LAST_IN_POLICY"
  }

  rule = local.rule_bodies[each.key]

  lifecycle {
    ignore_changes = [at] # create-only positioning; ordering owned by the move resource
  }
}

# Ordering + republish on changes.
resource "cato_bulk_socket_bypass_move_rule" "all_sb_rules" {
  depends_on = [cato_socket_bypass_section.sections, cato_socket_bypass_rule.rules]

  section_data = local.move_section_data
  rule_data    = local.move_rule_data

  # Reserved: uncomment once the provider adds section_to_start_after_id to this move-rule resource.
  # section_to_start_after_id = var.section_id_to_start_after != null ? var.section_id_to_start_after : null
}

# ───────────────────────────────────────────────────────────────────────────
# Brownfield adoption — import_from_ids (Terraform >= 1.16; import blocks in a
# module). When var.import_from_ids = true, adopt this family's existing objects
# into state by their Cato id (read from the same export JSON parsed above)
# instead of creating them. Each for_each mirrors the matching resource's
# for_each key EXACTLY so the import targets line up; the id comes from the
# export. When false (default) every for_each is {} -> no imports, normal create.
# Sections with no section_id (default-only / placeholder) are skipped: nothing
# to import, so they are created. The policy toggle, move-rule, and guard
# resources are synthetic (no live object) and are never imported.
# ───────────────────────────────────────────────────────────────────────────
import {
  for_each = var.import_from_ids ? {
    for k, s in local.sections_data : k => s
    if try(s.section_id, null) != null && try(s.section_id, "") != ""
  } : {}
  to = cato_socket_bypass_section.sections[each.key]
  id = each.value.section_id
}

import {
  for_each = var.import_from_ids ? local.rules_by_name : {}
  to       = cato_socket_bypass_rule.rules[each.key]
  id       = each.value.rule.id
}
