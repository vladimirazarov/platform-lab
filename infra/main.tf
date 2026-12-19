# Bootstrap: the only resources that are not managed by Argo CD.
#
#   cluster (swappable module) -> Gateway API CRDs -> Cilium (CNI) -> secrets -> Argo CD -> root Application
#
# After the root Application exists, Git is the only way to change the cluster.

locals {
  versions = {
    gateway_api = "v1.6.3" # the version Cilium 1.20 is built and tested against
    cilium      = "1.20.6"
    argo_cd     = "10.20.12" # chart; Argo CD v3.6.6
    argocd_apps = "2.0.10"
  }
}

module "cluster" {
  source = "./modules/kind-cluster"

  name            = var.cluster_name
  backup_dir      = var.backup_dir
  kubeconfig_path = var.kubeconfig_path

  registry_mirrors_dir = abspath("${path.module}/registry-mirrors")
}

provider "helm" {
  kubernetes = {
    host                   = module.cluster.endpoint
    cluster_ca_certificate = module.cluster.cluster_ca_certificate
    client_certificate     = module.cluster.client_certificate
    client_key             = module.cluster.client_key
  }
}

# Cilium reads the Gateway API CRDs at start-up, so they must exist before it.
resource "terraform_data" "gateway_api_crds" {
  triggers_replace = [module.cluster.endpoint, local.versions.gateway_api]

  provisioner "local-exec" {
    command = "kubectl apply --server-side -f https://github.com/kubernetes-sigs/gateway-api/releases/download/${local.versions.gateway_api}/standard-install.yaml"
    environment = {
      KUBECONFIG = module.cluster.kubeconfig_path
    }
  }
}

resource "helm_release" "cilium" {
  name       = "cilium"
  namespace  = "kube-system"
  repository = "https://helm.cilium.io"
  chart      = "cilium"
  version    = local.versions.cilium
  wait       = true
  timeout    = 600

  values = [templatefile("${path.module}/values/cilium.yaml", {
    api_server_host = module.cluster.api_server_host
  })]

  depends_on = [terraform_data.gateway_api_crds]
}

# Namespaces and Secrets created from the local secrets file. Never stored in Git or in OpenTofu state.
resource "terraform_data" "bootstrap_secrets" {
  triggers_replace = [module.cluster.endpoint, filesha256(var.secrets_file)]

  provisioner "local-exec" {
    command = "${path.module}/../scripts/bootstrap-secrets.sh"
    environment = {
      KUBECONFIG   = module.cluster.kubeconfig_path
      SECRETS_FILE = var.secrets_file
    }
  }

  depends_on = [helm_release.cilium]
}

resource "helm_release" "argocd" {
  name             = "argocd"
  namespace        = "argocd"
  create_namespace = true
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = local.versions.argo_cd
  wait             = true
  timeout          = 600

  values = [file("${path.module}/values/argocd.yaml")]

  depends_on = [helm_release.cilium]
}

resource "helm_release" "root_app" {
  name       = "root"
  namespace  = "argocd"
  repository = "https://argoproj.github.io/argo-helm"
  chart      = "argocd-apps"
  version    = local.versions.argocd_apps

  values = [yamlencode({
    applications = {
      root = {
        namespace  = "argocd"
        project    = "default"
        finalizers = ["resources-finalizer.argocd.argoproj.io"]
        source = {
          repoURL        = var.repo_url
          targetRevision = var.target_revision
          path           = "platform/apps"
        }
        destination = {
          server    = "https://kubernetes.default.svc"
          namespace = "argocd"
        }
        syncPolicy = {
          automated = { prune = true, selfHeal = true }
          retry = {
            limit   = 10
            backoff = { duration = "10s", factor = 2, maxDuration = "3m" }
          }
        }
      }
    }
  })]

  depends_on = [helm_release.argocd, terraform_data.bootstrap_secrets]
}
