output "ip" {
  description = "Static public IP of the VM: create a DNS A record pointing here"
  value       = google_compute_address.ip.address
}

output "vm_name" {
  value = google_compute_instance.vm.name
}

output "zone" {
  value = var.zone
}

output "backup_bucket" {
  description = "Nightly backup bucket (the VM can only write to it)"
  value       = google_storage_bucket.backup.name
}

output "ssh" {
  description = "How to get into the VM (only through IAP, with your Google account)"
  value       = "gcloud compute ssh ${google_compute_instance.vm.name} --zone ${var.zone} --tunnel-through-iap --project ${var.project_id}"
}
