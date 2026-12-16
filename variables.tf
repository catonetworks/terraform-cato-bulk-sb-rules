variable "sb_rules_json_file_path" {
  description = "Path to the Socket Bypass JSON export produced by `catocli export sb_rules` (data.policy.socketBypass.policy root)."
  type        = string
}

variable "policy_enabled" {
  description = "Manage the account-level Socket Bypass policy toggle. null leaves the toggle unmanaged; true/false manages it via cato_socket_bypass_policy."
  type        = bool
  default     = null
}

variable "allow_empty_policy" {
  type        = bool
  default     = false
  description = "Safety guard: fail planning when the policy JSON contains 0 rules unless explicitly allowed. Protects against a truncated or wrong-tenant export destroying the live policy. Set true only for intentional greenfield/teardown."
}

variable "section_id_to_start_after" {
  type        = string
  description = "ID of the section after which to start adding this policy's rules/sections. Accepted for interface parity across the catonetworks/bulk-* modules; NOT yet honored for this family -- the provider's move-rule resource for this policy type has no section_to_start_after_id attribute (ao/private-access have no move-rule resource at all). Reserved for when the provider adds it."
  default     = null
}

variable "import_from_ids" {
  type        = bool
  default     = false
  description = <<-EOT
    Brownfield adoption toggle. When true, this module's sections, rules,
    sub-policies, and sub-rules are IMPORTED from their existing Cato ids (read
    from the same rules JSON export this module already parses) instead of being
    created -- adopting a tenant that already contains these objects. When false
    (default) the module creates them normally. Requires Terraform >= 1.16.0
    (import blocks inside modules).
  EOT
}
