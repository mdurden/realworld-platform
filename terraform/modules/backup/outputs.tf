output "vault_name" {
  value = aws_backup_vault.this.name
}

output "plan_id" {
  value = aws_backup_plan.this.id
}

output "selection_tag" {
  description = "Tag to put on any resource that must be backed up by this plan."
  value       = { "backup-plan" = var.name }
}
