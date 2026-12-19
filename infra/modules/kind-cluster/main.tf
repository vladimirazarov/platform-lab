# Swappable cluster module. Contract (outputs): endpoint, api_server_host, CA, client credentials,
# kubeconfig_path. A cloud module (EKS, AKS, GKE) that provides the same outputs replaces this one;
# nothing above it changes except the Cilium values for the API server host.

resource "kind_cluster" "this" {
  name            = var.name
  node_image      = var.node_image
  kubeconfig_path = var.kubeconfig_path
  # Nodes stay NotReady until Cilium is installed, so do not wait here.
  wait_for_ready = false

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    networking {
      disable_default_cni = true
      kube_proxy_mode     = "none"
    }

    # The control-plane node is the edge: host 80/443 reach Envoy's listeners 8080/8443.
    # Observability is scheduled here too, so stopping a worker in a drill never stops the measurements.
    node {
      role = "control-plane"

      extra_port_mappings {
        container_port = 8080
        host_port      = 80
        listen_address = "127.0.0.1"
        protocol       = "TCP"
      }
      extra_port_mappings {
        container_port = 8443
        host_port      = 443
        listen_address = "127.0.0.1"
        protocol       = "TCP"
      }

      extra_mounts {
        host_path      = var.backup_dir
        container_path = "/backups"
      }
    }

    dynamic "node" {
      for_each = range(var.workers)
      content {
        role = "worker"
        extra_mounts {
          host_path      = var.backup_dir
          container_path = "/backups"
        }
      }
    }
  }
}
