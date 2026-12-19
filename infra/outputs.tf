output "kubeconfig_path" {
  description = "export KUBECONFIG=<this> to use kubectl against the lab."
  value       = module.cluster.kubeconfig_path
}

output "cluster_name" {
  value = var.cluster_name
}
