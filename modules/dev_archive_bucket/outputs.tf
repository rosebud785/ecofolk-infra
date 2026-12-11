output "bucket_name" {
  value       = google_storage_bucket.dev_archive.name
  description = "The archive bucket's name (<project_id>-dev-archive)."
}

output "resource_names" {
  value       = ["google_storage_bucket/${google_storage_bucket.dev_archive.name}"]
  description = "Every resource name this module sets, as <type>/<name>."
}
