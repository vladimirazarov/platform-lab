output "endpoint" {
  value = kind_cluster.this.endpoint
}

# Address at which nodes (and Cilium, which replaces kube-proxy) reach the API server.
output "api_server_host" {
  value = "${var.name}-control-plane"
}

output "cluster_ca_certificate" {
  value = kind_cluster.this.cluster_ca_certificate
}

output "client_certificate" {
  value = kind_cluster.this.client_certificate
}

output "client_key" {
  value     = kind_cluster.this.client_key
  sensitive = true
}

output "kubeconfig_path" {
  value = kind_cluster.this.kubeconfig_path
}
