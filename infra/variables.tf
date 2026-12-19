variable "cluster_name" {
  description = "Name of the cluster. With kind it is also the prefix of the node container names."
  type        = string
  default     = "platform-lab"
}

variable "repo_url" {
  description = "Git repository that Argo CD reconciles. Every change to the cluster after bootstrap goes through it."
  type        = string
  default     = "https://github.com/vladimirazarov/platform-lab.git"
}

variable "target_revision" {
  description = "Branch, tag or commit that the root Application follows."
  type        = string
  default     = "main"
}

variable "backup_dir" {
  description = "Absolute host directory mounted into every node at /backups. It is outside the cluster, so it survives `make down`."
  type        = string
}

variable "secrets_file" {
  description = "Absolute path of the local, never-committed env file that holds bootstrap secrets."
  type        = string
}

variable "kubeconfig_path" {
  description = "Where the kubeconfig of the new cluster is written."
  type        = string
}
