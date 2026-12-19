variable "name" {
  type = string
}

variable "node_image" {
  description = "Node image for kind v0.33 (Kubernetes v1.37.0), pinned by digest."
  type        = string
  default     = "kindest/node:v1.37.0@sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5"
}

variable "workers" {
  type    = number
  default = 3
}

variable "backup_dir" {
  type = string
}

variable "kubeconfig_path" {
  type = string
}

variable "registry_mirrors_dir" {
  description = "Directory of containerd hosts.toml mirror files, mounted into every node."
  type        = string
}
